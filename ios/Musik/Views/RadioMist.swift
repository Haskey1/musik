import SwiftUI
import UIKit

struct RadioPalette: Equatable {
    private(set) var primary = 0.067
    private(set) var secondary = 0.41

    init(tint: UIColor? = nil) {
        var hue: CGFloat = 0
        var saturation: CGFloat = 0
        guard let tint, tint.getHue(&hue, saturation: &saturation, brightness: nil, alpha: nil),
              saturation > 0.2 else { return }
        primary = Double(hue)
        secondary = (primary + 0.12).truncatingRemainder(dividingBy: 1)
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

struct RadioPaletteTransition {
    var previous = RadioPalette()
    var target = RadioPalette()
    var startedAt = Date.distantPast

    func palette(at date: Date) -> RadioPalette {
        let fraction = min(max(date.timeIntervalSince(startedAt) / 0.85, 0), 1)
        return target.blended(from: previous, amount: fraction * fraction * (3 - 2 * fraction))
    }
}

struct RadioMist: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var isVisible = false
    @State private var textures: RadioMistTextures?

    let isPlaying: Bool
    let animate: Bool
    let meter: PlaybackAudioMeter
    let colors: RadioPaletteTransition

    var body: some View {
        let paused = reduceMotion || !animate || !isVisible || scenePhase != .active
        TimelineView(.animation(minimumInterval: 1.0 / (isPlaying ? 30 : 20), paused: paused)) { timeline in
            let elapsed = timeline.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 18)
            let phase = reduceMotion ? 0 : CGFloat(elapsed / 18 * 2 * .pi)
            let palette = paused ? colors.target : colors.palette(at: timeline.date)
            let levels = reduceMotion ? PlaybackAudioLevels() : meter.read(requestSamples: isPlaying && !paused)
            Canvas(opaque: true) { context, size in
                draw(in: context, size: size, phase: phase, palette: palette, levels: levels)
            }
        }
        .task {
            textures = await Task.detached(priority: .utility) { RadioMistTextures.shared }.value
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onAppear { isVisible = true }
        .onDisappear { isVisible = false }
    }

    private func draw(in context: GraphicsContext, size: CGSize, phase: CGFloat,
                      palette: RadioPalette, levels: PlaybackAudioLevels) {
        let span = min(size.width, size.height)
        let level = CGFloat(levels.level)
        let bass = CGFloat(levels.bass)
        let bounds = Path(CGRect(origin: .zero, size: size))
        let warm = Color(hue: palette.primary, saturation: 0.76, brightness: 0.99)
        let cool = Color(hue: palette.secondary, saturation: 0.66, brightness: 0.95)
        let light = Color(hue: palette.primary, saturation: 0.36, brightness: 1)

        context.fill(bounds, with: .linearGradient(
            Gradient(colors: [Color(hue: palette.primary, saturation: 0.56, brightness: 0.26),
                              Color(hue: palette.secondary, saturation: 0.48, brightness: 0.23),
                              Theme.background]),
            startPoint: .zero, endPoint: CGPoint(x: size.width * 0.85, y: size.height)
        ))

        let core = CGPoint(x: size.width * 0.65 + span * 0.14 * sin(phase),
                           y: size.height * 0.31 + span * 0.07 * cos(2 * phase))
        context.fill(bounds, with: .radialGradient(
            Gradient(stops: [
                .init(color: light.opacity(0.42 + 0.32 * Double(bass)), location: 0),
                .init(color: warm.opacity(0.27 + 0.15 * Double(bass)), location: 0.39),
                .init(color: cool.opacity(0.12), location: 0.72),
                .init(color: .clear, location: 1),
            ]),
            center: core, startRadius: 0, endRadius: span * (0.48 + 0.21 * bass)
        ))

        // Three clouds drift at different depths. Bass expands the warm core, while
        // the full signal lights up the cooler cloud at the edge of the portrait.
        if let textures {
            drawCloud(textures.outer, in: context, tint: cool,
                      at: CGPoint(x: size.width * 0.77 + span * 0.16 * cos(phase + 1.2),
                                  y: size.height * 0.44 + span * 0.15 * sin(phase + 0.7)),
                      width: span * (1.85 + 0.24 * level), height: span * 1.54,
                      angle: -24 + 19 * sin(phase), opacity: 0.50 + 0.32 * Double(level))
            drawCloud(textures.core, in: context, tint: light, at: core,
                      width: span * (1.31 + 0.47 * bass), height: span * (1.27 + 0.31 * bass),
                      angle: 18 * cos(phase), opacity: 0.56 + 0.30 * Double(bass))
            drawCloud(textures.outer, in: context, tint: warm,
                      at: CGPoint(x: size.width * 0.60 - span * 0.14 * cos(phase),
                                  y: size.height * 0.65 + span * 0.07 * sin(2 * phase)),
                      width: span * 1.73, height: span * (0.92 + 0.15 * level),
                      angle: 145 + 16 * cos(phase + 0.7), opacity: 0.29 + 0.13 * Double(level))
        }
    }

    private func drawCloud(_ texture: CGImage?, in context: GraphicsContext, tint: Color,
                           at center: CGPoint, width: CGFloat, height: CGFloat,
                           angle: CGFloat, opacity: Double) {
        guard let texture else { return }
        var layer = context
        layer.translateBy(x: center.x, y: center.y)
        layer.rotate(by: .degrees(Double(angle)))
        layer.opacity = opacity
        var image = layer.resolve(Image(decorative: texture, scale: 1).renderingMode(.template))
        image.shading = .color(tint)
        layer.draw(image, in: CGRect(x: -width / 2, y: -height / 2, width: width, height: height))
    }
}

/// Bake soft, irregular opacity once. Each animation frame only moves and tints
/// these small textures, without evaluating noise or applying a screen-sized blur.
private struct RadioMistTextures: Sendable {
    static let shared = RadioMistTextures(core: makeCloud(seed: 19), outer: makeCloud(seed: 57))

    let core: CGImage?
    let outer: CGImage?

    private static func makeCloud(seed: UInt32) -> CGImage? {
        let side = 128
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        for y in 0..<side {
            for x in 0..<side {
                let u = Double(x) / Double(side - 1) * 2 - 1
                let v = Double(y) / Double(side - 1) * 2 - 1
                let radius = hypot(u, v)
                guard radius < 1 else { continue }

                let warpX = u + 0.42 * (noise(2.2 * u + 5, 2.2 * v, seed: seed) - 0.5)
                let warpY = v + 0.36 * (noise(2.2 * u, 2.2 * v + 5, seed: seed) - 0.5)
                let shape = 0.61 * noise(2.4 * warpX, 2.7 * warpY, seed: seed)
                    + 0.26 * noise(5.1 * warpX, 6.4 * warpY, seed: seed &+ 71)
                    + 0.13 * noise(10.5 * warpX, 13.2 * warpY, seed: seed &+ 142)
                let alpha = (1 - smooth(0.13, 1, radius)) * smooth(0.16, 0.79, shape)
                let value = UInt8((255 * alpha).rounded())
                let pixel = (y * side + x) * 4
                pixels[pixel] = value
                pixels[pixel + 1] = value
                pixels[pixel + 2] = value
                pixels[pixel + 3] = value
            }
        }
        guard let provider = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
        return CGImage(width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 32,
                       bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    private static func noise(_ x: Double, _ y: Double, seed: UInt32) -> Double {
        let ix = Int(floor(x))
        let iy = Int(floor(y))
        let tx = smooth(0, 1, x - Double(ix))
        let ty = smooth(0, 1, y - Double(iy))
        let top = lattice(ix, iy, seed: seed) * (1 - tx) + lattice(ix + 1, iy, seed: seed) * tx
        let bottom = lattice(ix, iy + 1, seed: seed) * (1 - tx) + lattice(ix + 1, iy + 1, seed: seed) * tx
        return top * (1 - ty) + bottom * ty
    }

    private static func lattice(_ x: Int, _ y: Int, seed: UInt32) -> Double {
        var hash = (UInt32(truncatingIfNeeded: x) &* 0x8da6b343)
            ^ (UInt32(truncatingIfNeeded: y) &* 0xd8163841) ^ (seed &* 0x9e3779b9)
        hash = (hash ^ (hash >> 16)) &* 0x7feb352d
        hash = (hash ^ (hash >> 15)) &* 0x846ca68b
        return Double((hash ^ (hash >> 16)) & 0xffff) / 65_535
    }

    private static func smooth(_ low: Double, _ high: Double, _ value: Double) -> Double {
        let fraction = min(max((value - low) / (high - low), 0), 1)
        return fraction * fraction * (3 - 2 * fraction)
    }
}
