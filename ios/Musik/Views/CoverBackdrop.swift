import CoreImage
import SwiftUI
import UIKit

/// The current cover becomes ambient light behind the player. Its dominant hue
/// supplies the glow, while a heavily blurred copy gives the background depth.
/// The mini player prepares the first frame before the zoom starts.
struct CoverBackdrop: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme
    let trackId: Int?
    @State private var artwork: PlayerBackdropArtwork?
    @State private var preparedID: Int?

    init(trackId: Int?, preview: PlayerCoverPreview?) {
        self.trackId = trackId
        _artwork = State(initialValue: preview?.background)
        _preparedID = State(initialValue: preview?.key.trackId)
    }

    var body: some View {
        ZStack {
            Theme.background
            if let artwork {
                ZStack {
                    GeometryReader { geometry in
                        Image(uiImage: artwork.image)
                            .resizable()
                            .scaledToFill()
                            .frame(width: geometry.size.width, height: geometry.size.height)
                            .scaleEffect(1.45)
                            .opacity(scheme == .dark ? 0.85 : 0.50)
                    }
                    if let tint = artwork.tint {
                        let primary = Color(tint)
                        let secondary = scheme == .dark ? primary : Color(artwork.secondary ?? tint)
                        RadialGradient(colors: [primary.opacity(0.9), primary.opacity(0.4), .clear],
                                       center: .top, startRadius: 10, endRadius: 620)
                        RadialGradient(colors: [secondary.opacity(scheme == .dark ? 0.36 : 0.62), .clear],
                                       center: UnitPoint(x: 0.16, y: 0.62), startRadius: 0, endRadius: 320)
                    }
                }
                .id(ObjectIdentifier(artwork))
                .transition(.opacity)
            }
            if scheme == .dark {
                Color.black.opacity(0.18)
                LinearGradient(colors: [.clear, Theme.background.opacity(0.1), Theme.background.opacity(0.6)],
                               startPoint: .top, endPoint: .bottom)
            } else {
                // Leave the most colour around the cover, protect the header and transport.
                LinearGradient(stops: [
                    .init(color: .white.opacity(0.68), location: 0),
                    .init(color: .white.opacity(0.42), location: 0.30),
                    .init(color: .white.opacity(0.68), location: 0.56),
                    .init(color: .white.opacity(0.79), location: 1)
                ], startPoint: .top, endPoint: .bottom)
            }
        }
        .clipped()
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .task(id: trackId) {
            guard preparedID != trackId else { return }
            var prepared: PlayerBackdropArtwork?
            if let trackId, let source = await CoverColor.thumbnail(for: trackId), !Task.isCancelled {
                prepared = await Task.detached(priority: .utility) {
                    PlayerBackdropArtwork.prepare(source)
                }.value
            }
            guard !Task.isCancelled else { return }
            preparedID = trackId
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.45)) { artwork = prepared }
        }
    }
}

struct PlayerCoverPreview {
    let key: ArtworkView.LoadKey
    let image: UIImage
    fileprivate let background: PlayerBackdropArtwork

    // Keep only the current preview. Sharing the task also coalesces simultaneous
    // misses across tabs. Require the same decoded source to respect image cache resets.
    @MainActor private static var latest: (key: ArtworkView.LoadKey, source: UIImage,
                                           task: Task<PlayerCoverPreview, Never>)?

    @MainActor static func prepare(key: ArtworkView.LoadKey, image: UIImage) async -> PlayerCoverPreview {
        if let latest, latest.key == key, latest.source === image {
            return await latest.task.value
        }
        let task = Task.detached(priority: .utility) {
            PlayerCoverPreview(key: key, image: image, background: PlayerBackdropArtwork.prepare(image))
        }
        latest = (key, image, task)
        return await task.value
    }
}

/// Small, pre-blurred covers keep full-screen blur passes out of the sheet animation.
fileprivate final class PlayerBackdropArtwork {
    private static let cache: NSCache<UIImage, PlayerBackdropArtwork> = {
        let cache = NSCache<UIImage, PlayerBackdropArtwork>()
        cache.countLimit = 48
        return cache
    }()
    private static let context = CIContext(options: [.useSoftwareRenderer: true])

    let image: UIImage
    let tint: UIColor?

    let secondary: UIColor?

    private init(image: UIImage, tint: UIColor?, secondary: UIColor?) {
        self.secondary = secondary
        self.image = image
        self.tint = tint
    }

    static func prepare(_ source: UIImage) -> PlayerBackdropArtwork {
        if let cached = cache.object(forKey: source) { return cached }
        var image = source
        if let input = CIImage(image: source, options: [.applyOrientationProperty: true]) {
            let scale = 48 / max(input.extent.width, input.extent.height, 1)
            let thumbnail = input.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            let blurred = thumbnail.clampedToExtent()
                .applyingGaussianBlur(sigma: 8)
                .cropped(to: thumbnail.extent)
                .applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 1.35])
            if let rendered = context.createCGImage(blurred, from: blurred.extent) {
                image = UIImage(cgImage: rendered)
            }
        }
        let palette = CoverColor.palette(in: source)
        let result = PlayerBackdropArtwork(image: image, tint: palette?.primary, secondary: palette?.secondary)
        cache.setObject(result, forKey: source)
        return result
    }
}

enum CoverColor {
    private static let cache: NSCache<UIImage, UIColor> = {
        let cache = NSCache<UIImage, UIColor>()
        cache.countLimit = 80
        return cache
    }()

    static func color(for trackId: Int) async -> UIColor? {
        guard let image = await thumbnail(for: trackId), !Task.isCancelled else { return nil }
        return await Task.detached(priority: .utility) { color(forArtwork: image) }.value
    }

    fileprivate static func thumbnail(for trackId: Int) async -> UIImage? {
        if await OfflineStore.shared.isSaved(trackId),
           let local = await OfflineStore.savedArtwork(trackId, size: 96) {
            return local
        }
        guard let url = ImageLoader.shared.api?.artworkURL(trackId: trackId, width: 96) else { return nil }
        return await ImageLoader.shared.image(url)
    }

    fileprivate static func color(forArtwork image: UIImage) -> UIColor? {
        if let hit = cache.object(forKey: image) { return hit }
        let color = dominant(in: image)
        if let color { cache.setObject(color, forKey: image) }
        return color
    }

    /// The most common hue among colourful pixels (12 hue bins, weighted by saturation),
    /// averaged and toned; a near-colourless cover gives a grey of its own lightness.
    static func dominant(in image: UIImage) -> UIColor? {
        palette(in: image)?.primary
    }

    static func palette(in image: UIImage) -> (primary: UIColor, secondary: UIColor)? {
        let side = 24
        guard let cg = image.cgImage else { return nil }
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        guard let ctx = CGContext(data: &pixels, width: side, height: side, bitsPerComponent: 8,
                                  bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .medium
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: side, height: side))

        var bins = Array(repeating: (w: 0.0, r: 0.0, g: 0.0, b: 0.0), count: 12)
        var colourful = 0.0, lightSum = 0.0
        let count = Double(side * side)
        for i in stride(from: 0, to: pixels.count, by: 4) {
            let r = Double(pixels[i]) / 255, g = Double(pixels[i + 1]) / 255, b = Double(pixels[i + 2]) / 255
            let mx = max(r, g, b), mn = min(r, g, b)
            let light = (mx + mn) / 2
            lightSum += light
            let sat = mx == 0 ? 0 : (mx - mn) / mx
            guard sat > 0.2, mx > 0.15, mx < 0.98 || sat > 0.4 else { continue }
            var hue: Double
            let d = mx - mn
            if mx == r { hue = (g - b) / d } else if mx == g { hue = 2 + (b - r) / d } else { hue = 4 + (r - g) / d }
            hue = (hue / 6).truncatingRemainder(dividingBy: 1)
            if hue < 0 { hue += 1 }
            let bin = min(Int(hue * 12), 11)
            let w = sat * (0.5 + mx / 2)
            bins[bin].w += w; bins[bin].r += r * w; bins[bin].g += g * w; bins[bin].b += b * w
            colourful += 1
        }

        if colourful / count < 0.08 {
            // black-and-white or nearly: a grey, lighter for light covers
            let light = lightSum / count
            let grey = UIColor(white: 0.30 + 0.25 * light, alpha: 1)
            return (grey, grey)
        }
        guard let index = bins.indices.max(by: { bins[$0].w < bins[$1].w }), bins[index].w > 0 else { return nil }
        func tone(_ i: Int) -> UIColor {
            let bin = bins[i]
            let base = UIColor(red: bin.r / bin.w, green: bin.g / bin.w, blue: bin.b / bin.w, alpha: 1)
            var h: CGFloat = 0, s: CGFloat = 0, v: CGFloat = 0, a: CGFloat = 0
            base.getHue(&h, saturation: &s, brightness: &v, alpha: &a)
            return UIColor(hue: h, saturation: min(max(s, 0.35), 0.7),
                           brightness: min(max(v * 0.75, 0.38), 0.58), alpha: 1)
        }
        // Reject adjacent hue bins (including red across the wrap) and tiny accents.
        let other = bins.indices.filter {
            let distance = abs($0 - index)
            return distance >= 2 && distance <= 10 && bins[$0].w >= bins[index].w * 0.12
        }.max { bins[$0].w < bins[$1].w }
        let primary = tone(index)
        return (primary, other.map(tone) ?? primary)
    }
}

extension UIColor {
    func withBrightness(factor: CGFloat) -> UIColor {
        var h: CGFloat = 0, s: CGFloat = 0, v: CGFloat = 0, a: CGFloat = 0
        guard getHue(&h, saturation: &s, brightness: &v, alpha: &a) else { return self }
        return UIColor(hue: h, saturation: s, brightness: v * factor, alpha: a)
    }
}
