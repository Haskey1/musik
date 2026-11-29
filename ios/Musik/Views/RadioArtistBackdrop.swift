import SwiftUI
import UIKit
import Vision
import ImageIO
import CoreImage

/// Chooses a real artist photo for the home radio hero only when Vision can
/// find a person in it. The current cover supplies the palette of the light behind it.
struct RadioArtistBackdrop: View {
    @ObservedObject private var photos = ArtistPhotos.shared

    let artist: String?
    let fallbackTrackId: Int?
    let isPlaying: Bool
    let animate: Bool
    let meter: PlaybackAudioMeter

    @State private var artistImage: UIImage?
    @State private var palette = RadioPalette()
    @State private var previousPalette = RadioPalette()
    @State private var paletteChangedAt = Date.distantPast

    private var artistURL: URL? {
        photos.fullURL(for: artist, api: ImageLoader.shared.api)
    }

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                RadioLightWaves(isPlaying: isPlaying, animate: animate, meter: meter,
                                palette: palette, previousPalette: previousPalette,
                                paletteChangedAt: paletteChangedAt)

                if let artistImage {
                    portrait(artistImage, width: geometry.size.width * 0.76, height: geometry.size.height)
                        .mask {
                            LinearGradient(stops: [
                                .init(color: .clear, location: 0),
                                .init(color: .white, location: 0.22),
                                .init(color: .white, location: 0.9),
                                .init(color: .clear, location: 1),
                            ], startPoint: .leading, endPoint: .trailing)
                        }
                        .frame(width: geometry.size.width, height: geometry.size.height,
                               alignment: .bottomTrailing)
                        .id(artistImage)
                        .transition(.opacity)
                }

                LinearGradient(
                    stops: [
                        .init(color: Color.black.opacity(0.5), location: 0),
                        .init(color: Color.black.opacity(0.24), location: 0.44),
                        .init(color: .clear, location: 0.8),
                    ],
                    startPoint: .leading,
                    endPoint: .trailing
                )
                LinearGradient(colors: [.clear, .clear, Color.black.opacity(0.55)],
                               startPoint: .top, endPoint: .bottom)
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
            .clipped()
        }
        .task(id: artistURL) {
            await loadPortrait(from: artistURL)
        }
        .task(id: fallbackTrackId) {
            let tint: UIColor?
            if let fallbackTrackId {
                tint = await CoverColor.color(for: fallbackTrackId)
            } else {
                tint = nil
            }
            guard !Task.isCancelled else { return }
            previousPalette = palette
            palette = RadioPalette(tint: tint)
            paletteChangedAt = Date()
        }
    }

    private func portrait(_ image: UIImage, width: CGFloat, height: CGFloat) -> some View {
        Image(uiImage: image)
            .resizable()
            .scaledToFit()
            .mask {
                LinearGradient(stops: [
                    .init(color: .clear, location: 0),
                    .init(color: .white, location: 0.12),
                    .init(color: .white, location: 0.94),
                    .init(color: .clear, location: 1),
                ], startPoint: .top, endPoint: .bottom)
            }
            .frame(width: width, height: height, alignment: .bottomTrailing)
    }

    @MainActor
    private func loadPortrait(from artistURL: URL?) async {
        var portrait: UIImage?
        if let artistURL, let image = await ImageLoader.shared.image(artistURL) {
            guard !Task.isCancelled else { return }
            portrait = await Task.detached(priority: .utility) {
                HeroImageAnalysis.cutout(from: image)
            }.value
        }
        guard !Task.isCancelled else { return }
        withAnimation(.easeOut(duration: 0.42)) { artistImage = portrait }
    }
}

private struct RadioPalette {
    var primary = 0.067
    var secondary = 0.41

    init(tint: UIColor? = nil) {
        var hue: CGFloat = 0
        var saturation: CGFloat = 0
        guard let tint, tint.getHue(&hue, saturation: &saturation, brightness: nil, alpha: nil),
              saturation > 0.2 else { return }
        primary = Double(hue)
        secondary = (primary + 0.19).truncatingRemainder(dividingBy: 1)
    }

    func blended(from previous: Self, amount: Double) -> Self {
        func interpolate(_ start: Double, _ end: Double) -> Double {
            let shortest = (end - start + 1.5).truncatingRemainder(dividingBy: 1) - 0.5
            return (start + shortest * amount + 1).truncatingRemainder(dividingBy: 1)
        }
        var result = self
        result.primary = interpolate(previous.primary, primary)
        result.secondary = interpolate(previous.secondary, secondary)
        return result
    }
}

private struct RadioLightWaves: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var isVisible = false

    let isPlaying: Bool
    let animate: Bool
    let meter: PlaybackAudioMeter
    let palette: RadioPalette
    let previousPalette: RadioPalette
    let paletteChangedAt: Date

    var body: some View {
        let paused = reduceMotion || !animate || !isVisible || scenePhase != .active
        TimelineView(.animation(minimumInterval: 1.0 / (isPlaying ? 30 : 20), paused: paused)) { timeline in
            let elapsed = timeline.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 12)
            let phase = reduceMotion ? 0 : CGFloat(elapsed / 12 * 2 * .pi)
            let progress = paused ? 1 : min(max(timeline.date.timeIntervalSince(paletteChangedAt) / 0.65, 0), 1)
            let colors = palette.blended(from: previousPalette, amount: progress * progress * (3 - 2 * progress))
            let levels = isPlaying && !paused ? meter.read() : PlaybackAudioLevels()
            Canvas { context, size in
                drawWaves(in: context, size: size, phase: phase, palette: colors, levels: levels)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onAppear { isVisible = true }
        .onDisappear { isVisible = false }
    }

    private func drawWaves(in context: GraphicsContext, size: CGSize, phase: CGFloat,
                           palette: RadioPalette, levels: PlaybackAudioLevels) {
        let span = min(size.width, size.height)
        let center = CGPoint(x: size.width * 0.72, y: size.height * 0.42)
        let bounds = Path(CGRect(origin: .zero, size: size))
        let level = CGFloat(levels.level)
        let bass = CGFloat(levels.bass)
        let primary = Color(hue: palette.primary, saturation: 0.8, brightness: 0.95)
        let secondary = Color(hue: palette.secondary, saturation: 0.67, brightness: 0.83)
        let highlight = Color(hue: palette.primary, saturation: 0.31, brightness: 1)
        context.fill(bounds, with: .linearGradient(
            Gradient(colors: [Color(hue: palette.primary, saturation: 0.64, brightness: 0.52),
                              Color(hue: palette.secondary, saturation: 0.48, brightness: 0.25),
                              Theme.background]),
            startPoint: .zero, endPoint: CGPoint(x: size.width, y: size.height)
        ))
        context.fill(bounds, with: .radialGradient(
            Gradient(colors: [highlight.opacity(0.48 + 0.45 * Double(bass)), primary.opacity(0.68), .clear]),
            center: CGPoint(x: center.x + span * (0.05 + 0.16 * cos(phase)),
                            y: center.y + span * (0.1 * sin(phase) - 0.12)),
            startRadius: 0, endRadius: span * (0.48 + 0.19 * bass)
        ))
        context.fill(bounds, with: .radialGradient(
            Gradient(colors: [secondary.opacity(0.4 + 0.46 * Double(level)), secondary.opacity(0.22), .clear]),
            center: CGPoint(x: center.x + span * (0.13 - 0.19 * sin(phase)),
                            y: center.y + span * (0.27 + 0.14 * cos(phase))),
            startRadius: 0, endRadius: span * (0.48 + 0.14 * level)
        ))
        context.fill(bounds, with: .radialGradient(
            Gradient(colors: [primary.opacity(0.27 + 0.26 * Double(level)), .clear]),
            center: CGPoint(x: center.x - span * (0.33 + 0.12 * sin(2 * phase)),
                            y: center.y + span * (0.37 - 0.09 * cos(2 * phase))),
            startRadius: 0, endRadius: span * 0.4
        ))

        // Louder bass opens the contours outward while the glow follows the full signal.
        for index in 0..<5 {
            let offset = CGFloat(index - 2)
            let spread = offset * (0.043 + 0.025 * bass)
            let bend = sin(phase + offset * 0.44)
            var wave = Path()
            wave.move(to: CGPoint(x: center.x - span * 0.59, y: center.y + span * (0.52 + spread)))
            wave.addCurve(to: CGPoint(x: center.x + span * 0.47, y: center.y + span * (-0.48 + spread)),
                          control1: CGPoint(x: center.x - span * (0.42 + 0.08 * bass),
                                            y: center.y + span * (-0.08 + 0.17 * bend + spread)),
                          control2: CGPoint(x: center.x + span * (0.22 + 0.14 * bend + 0.11 * bass),
                                            y: center.y + span * (0.32 - 0.25 * bass + spread)))
            let centerLine = index == 2
            context.stroke(wave, with: .linearGradient(
                Gradient(colors: [.clear, highlight.opacity((centerLine ? 0.36 : 0.17) + 0.37 * Double(level)),
                                  secondary.opacity(0.28), .clear]),
                startPoint: CGPoint(x: center.x - span * 0.44, y: center.y + span * 0.15),
                endPoint: CGPoint(x: center.x + span * 0.39, y: center.y - span * 0.34)
            ), style: StrokeStyle(lineWidth: centerLine ? 1.5 + bass * 1.3 : 0.8, lineCap: .round))
        }
    }
}

private enum HeroImageAnalysis {
    static func cutout(from image: UIImage) -> UIImage? {
        guard image.size.width >= 500, image.size.height >= 500,
              let cgImage = image.cgImage else { return nil }

        let faces = VNDetectFaceRectanglesRequest()
        let people = VNDetectHumanRectanglesRequest()
        people.upperBodyOnly = false
        let segmentation = VNGeneratePersonSegmentationRequest()
        segmentation.qualityLevel = .balanced
        segmentation.outputPixelFormat = kCVPixelFormatType_OneComponent8
        let handler = VNImageRequestHandler(cgImage: cgImage, orientation: image.cgOrientation)
        try? handler.perform([faces, people, segmentation])

        let hasPerson = faces.results?.isEmpty == false || people.results?.isEmpty == false
        guard hasPerson, let mask = segmentation.results?.first?.pixelBuffer else { return nil }
        return personCutout(image, mask: mask)
    }

    private static func personCutout(_ image: UIImage, mask: CVPixelBuffer) -> UIImage? {
        guard let input = CIImage(image: image, options: [.applyOrientationProperty: true]) else { return nil }
        let rawMask = CIImage(cvPixelBuffer: mask)
        let scale = CGAffineTransform(scaleX: input.extent.width / rawMask.extent.width,
                                      y: input.extent.height / rawMask.extent.height)
        let fittedMask = rawMask.transformed(by: scale)
            .clampedToExtent()
            .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: 1.5])
            .cropped(to: input.extent)
        let transparent = CIImage(color: CIColor(red: 0, green: 0, blue: 0, alpha: 0))
            .cropped(to: input.extent)
        let output = input.applyingFilter("CIBlendWithMask", parameters: [
            kCIInputBackgroundImageKey: transparent,
            kCIInputMaskImageKey: fittedMask,
        ])
        let context = CIContext(options: [.useSoftwareRenderer: false])
        guard let rendered = context.createCGImage(output, from: input.extent) else { return nil }
        return UIImage(cgImage: rendered)
    }
}

private extension UIImage {
    var cgOrientation: CGImagePropertyOrientation {
        switch imageOrientation {
        case .up: return .up
        case .upMirrored: return .upMirrored
        case .down: return .down
        case .downMirrored: return .downMirrored
        case .left: return .left
        case .leftMirrored: return .leftMirrored
        case .right: return .right
        case .rightMirrored: return .rightMirrored
        @unknown default: return .up
        }
    }
}
