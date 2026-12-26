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
    let loaded: Bool
    let motion: HomeMistInput.PortraitMotion
    var textEdge: CGFloat = 0
    @Environment(\.colorScheme) private var scheme

    static func fadeStart(textEdge: CGFloat, width: CGFloat) -> CGFloat {
        guard width > 0 else { return 0.32 }
        return min(0.63, max(0.32, (textEdge + 8) / width))
    }

    private var portraitSource: RadioBackdropPresentation.PortraitSource? {
        if let url = photos.fullURL(for: artist, api: ImageLoader.shared.api) { return .photo(url) }
        return loaded ? .noneAvailable : nil
    }

    var body: some View {
        GeometryReader { geometry in
            if let current = presentation.portrait {
                let size = geometry.size
                let width = min(size.width * 0.94, size.height * 1.12)
                let edge = Self.fadeStart(textEdge: textEdge, width: size.width)
                Image(uiImage: current.image)
                    .resizable()
                    .scaledToFit()
                    .mask {
                        LinearGradient(stops: [
                            .init(color: .clear, location: 0),
                            .init(color: .white, location: 0.14),
                            .init(color: .white, location: 0.73),
                            .init(color: .clear, location: 1)
                        ], startPoint: .top, endPoint: .bottom)
                    }
                    .frame(width: width, height: size.height, alignment: .bottom)
                    .shadow(color: .black.opacity(scheme == .light ? 0.18 : 0), radius: 9, y: 4)
                    .position(x: size.width * max(0.76, edge + 0.23), y: size.height * 0.5)
                    .modifier(PortraitParallax(motion: motion, span: min(size.width, size.height)))
                    .frame(width: size.width, height: size.height)
                    .clipped()
                    .mask {
                        LinearGradient(stops: [
                            .init(color: .clear, location: edge),
                            .init(color: .white, location: min(1, max(0.63, edge + 0.13)))
                        ], startPoint: .leading, endPoint: .trailing)
                    }
                    .id(current.url)
                    .transition(.opacity)
            }
        }
        .task(id: portraitSource) {
            guard let source = portraitSource else { return }
            await presentation.loadPortrait(from: source, animated: !reduceMotion)
        }
    }
}

private struct PortraitParallax: ViewModifier {
    @ObservedObject var motion: HomeMistInput.PortraitMotion
    let span: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content.offset(reduceMotion ? .zero : HomeMistInput.Frame.portraitOffset(tilt: motion.tilt, span: span))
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
    @Published private(set) var rejectedURL: URL?
    @Published private(set) var colors = MistPaletteTransition()

    private var resolvedPortraitSource: PortraitSource?
    private var resolvedPaletteTrack: Int?

    func loadPortrait(from source: PortraitSource, animated: Bool) async {
        guard !Task.isCancelled, resolvedPortraitSource != source else { return }
        rejectedURL = nil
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
                rejectedURL = url
                setPortrait(nil, animated: animated)
            }
            return
        }
        guard !Task.isCancelled else { return }
        resolvedPortraitSource = source
        if cutout == nil { rejectedURL = url }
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
