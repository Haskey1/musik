import SwiftUI
import UIKit
import Vision
import ImageIO
import CoreImage

/// Chooses a real artist photo for the home radio hero only when Vision can
/// find a person in it. The current cover supplies the palette of the light behind it.
struct RadioArtistBackdrop: View {
    @ObservedObject private var photos = ArtistPhotos.shared
    @ObservedObject var presentation: RadioBackdropPresentation
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let artist: String?
    let fallbackTrackId: Int?
    let isPlaying: Bool
    let animate: Bool
    let loaded: Bool
    let meter: PlaybackAudioMeter

    private var portraitSource: RadioBackdropPresentation.PortraitSource? {
        if let url = photos.fullURL(for: artist, api: ImageLoader.shared.api) { return .photo(url) }
        return loaded ? .noneAvailable : nil
    }

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                MusicMist(colors: presentation.colors, animate: animate, audioActive: isPlaying) { active in
                    let levels = meter.read(requestSamples: active)
                    return MusicMist.Light(glow: CGFloat(levels.level), accent: CGFloat(levels.bass))
                }

                if let current = presentation.portrait {
                    portrait(current.image, width: geometry.size.width * 0.76, height: geometry.size.height)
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
                        .id(current.url)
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
        .task(id: portraitSource) {
            guard let source = portraitSource else { return }
            await presentation.loadPortrait(from: source, animated: !reduceMotion)
        }
        .task(id: fallbackTrackId) {
            if let fallbackTrackId { await presentation.loadPalette(for: fallbackTrackId) }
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
}

/// Lives with the tab container so a navigation transition cannot recreate the portrait.
@MainActor
final class RadioBackdropPresentation: ObservableObject {
    enum PortraitSource: Equatable {
        case photo(URL)
        case noneAvailable
    }

    struct Portrait {
        let url: URL
        let image: UIImage
    }

    @Published private(set) var portrait: Portrait?
    @Published private(set) var colors = MistPaletteTransition()

    private var resolvedPortraitSource: PortraitSource?
    private var resolvedPaletteTrack: Int?

    func loadPortrait(from source: PortraitSource, animated: Bool) async {
        guard !Task.isCancelled, resolvedPortraitSource != source else { return }
        guard case let .photo(url) = source else {
            resolvedPortraitSource = source
            setPortrait(nil, animated: animated)
            return
        }

        let cutout: UIImage?
        if let ready = ArtistPortraitCutout.cached(for: url) {
            cutout = ready
        } else if let original = await ImageLoader.shared.image(url), !Task.isCancelled {
            cutout = await ArtistPortraitCutout.prepare(original, for: url)
        } else {
            // A temporary artwork error can be retried on the next visit.
            if !Task.isCancelled {
                resolvedPortraitSource = nil
                setPortrait(nil, animated: animated)
            }
            return
        }
        guard !Task.isCancelled else { return }
        resolvedPortraitSource = source
        setPortrait(cutout.map { Portrait(url: url, image: $0) }, animated: animated)
    }

    func loadPalette(for trackId: Int) async {
        guard resolvedPaletteTrack != trackId else { return }
        let tint = await CoverColor.color(for: trackId)
        guard !Task.isCancelled else { return }
        resolvedPaletteTrack = tint == nil ? nil : trackId
        let next = MistPalette(tint: tint)
        guard next != colors.target else { return }
        colors = colors.moving(to: next)
    }

    private func setPortrait(_ next: Portrait?, animated: Bool) {
        guard portrait?.url != next?.url else { return }
        withAnimation(animated ? .easeInOut(duration: 0.45) : nil) { portrait = next }
    }
}

enum ArtistPortraitCutout {
    private static let cache: NSCache<NSURL, UIImage> = {
        let cache = NSCache<NSURL, UIImage>()
        cache.countLimit = 8
        cache.totalCostLimit = 24 * 1024 * 1024
        return cache
    }()

    static func cached(for url: URL) -> UIImage? { cache.object(forKey: url as NSURL) }

    static func prepare(_ image: UIImage, for url: URL) async -> UIImage? {
        if let ready = cached(for: url) { return ready }
        let result = await Task.detached(priority: .utility) { cutout(from: image) }.value
        if let result, let cgImage = result.cgImage {
            cache.setObject(result, forKey: url as NSURL, cost: cgImage.bytesPerRow * cgImage.height)
        }
        return result
    }

    private static func cutout(from image: UIImage) -> UIImage? {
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
