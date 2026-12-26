import SwiftUI
import UIKit

struct MistPalette: Equatable {
    private(set) var primary = 0.067
    private(set) var secondary = 0.41

    init(primary: Double, secondary: Double) {
        self.primary = primary
        self.secondary = secondary
    }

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

struct MistPaletteTransition {
    var previous = MistPalette()
    var target = MistPalette()
    var startedAt = Date.distantPast

    func palette(at date: Date) -> MistPalette {
        let fraction = min(max(date.timeIntervalSince(startedAt) / 0.85, 0), 1)
        return target.blended(from: previous, amount: fraction * fraction * (3 - 2 * fraction))
    }

    func moving(to next: MistPalette, at date: Date = Date()) -> Self {
        guard next != target else { return self }
        return Self(previous: palette(at: date), target: next, startedAt: date)
    }
}

struct MusicMist: View {
    enum Style: Equatable {
        case home(CGFloat)
        case recap
    }

    struct Light {
        var glow: CGFloat = 0
        var accent: CGFloat = 0
    }

    struct Cover {
        let rect: CGRect
        let displacement: CGVector
        let halo: CGFloat

        var center: CGPoint { CGPoint(x: rect.midX, y: rect.midY) }
        var width: CGFloat { max(rect.width, rect.height) }
        var weight: CGFloat { min(1, width / 145) }

        func push(_ point: CGPoint, phase: CGFloat) -> CGPoint {
            let dx = point.x - center.x
            let dy = point.y - center.y
            let distance = hypot(dx, dy)
            let influence = max(0, 1 - distance / (width * 0.94 + 44))
            let falloff = weight * influence * influence
            let distanceScale = max(distance, 26)
            let pressure = (42 + 8 * sin(phase)) / distanceScale
            let wakeX = min(23, max(-23, displacement.dx * 4))
            let wakeY = min(23, max(-23, displacement.dy * 4))
            return CGPoint(x: point.x + (dx * pressure + wakeX) * falloff,
                           y: point.y + (dy * pressure + wakeY) * falloff)
        }
    }

    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.recapDriftClock) private var driftClock
    @State private var isVisible = false
    @State private var textures: MusicMistTextures?

    let colors: MistPaletteTransition
    let animate: Bool
    var style: Style
    var audioActive = false
    var cover: ((Date) -> Cover?)? = nil
    var readLight: ((Bool) -> Light)? = nil
    var input: HomeMistInput? = nil

    var body: some View {
        let paused = reduceMotion || !animate || !isVisible || scenePhase != .active
        TimelineView(.animation(minimumInterval: 1.0 / (audioActive ? 30 : 20), paused: paused)) { timeline in
            let elapsed = driftClock.elapsed(timeline.date).truncatingRemainder(dividingBy: 18)
            let phase = reduceMotion ? 0 : CGFloat(elapsed / 18 * 2 * .pi)
            let palette = paused ? colors.target : colors.palette(at: timeline.date)
            let lighting = reduceMotion ? Light() : (readLight?(audioActive && !paused) ?? Light())
            let interaction = reduceMotion ? nil : input?.frame(at: timeline.date)
            let cover = self.cover?(timeline.date)
            Canvas(opaque: style == .recap) { context, size in
                draw(in: context, size: size, phase: phase, palette: palette, lighting: lighting,
                     cover: cover, interaction: interaction)
            }
        }
        .task {
            textures = await Task.detached(priority: .utility) { MusicMistTextures.shared }.value
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onChange(of: paused, initial: true) { _, stopped in input?.setActive(!stopped) }
        .onAppear { isVisible = true }
        .onDisappear {
            isVisible = false
            input?.setActive(false)
        }
    }

    private func draw(in context: GraphicsContext, size: CGSize, phase: CGFloat,
                      palette: MistPalette, lighting: Light, cover: Cover?, interaction: HomeMistInput.Frame?) {
        if case let .home(pageHeight) = style {
            drawHome(in: context, size: size, pageHeight: pageHeight, phase: phase,
                     palette: palette, lighting: lighting, interaction: interaction ?? .init())
            return
        }
        let span = min(size.width * 1.12, size.height * 0.86)
        let origin = UnitPoint(x: 0.61, y: 0.38)
        let level = lighting.glow
        let accent = lighting.accent
        let spread: CGFloat = 0.34
        let bounds = Path(CGRect(origin: .zero, size: size))
        let warm = Color(hue: palette.primary, saturation: 0.76, brightness: 0.99)
        let cool = Color(hue: palette.secondary, saturation: 0.66, brightness: 0.95)
        let light = Color(hue: palette.primary, saturation: 0.36, brightness: 1)
        func pushed(_ point: CGPoint) -> CGPoint { cover?.push(point, phase: phase) ?? point }

        context.fill(bounds, with: .linearGradient(
            Gradient(colors: [Color(hue: palette.primary, saturation: 0.56, brightness: 0.26),
                              Color(hue: palette.secondary, saturation: 0.48, brightness: 0.23),
                              Theme.background]),
            startPoint: .zero, endPoint: CGPoint(x: size.width * 0.85, y: size.height)
        ))

        let core = pushed(CGPoint(x: size.width * origin.x + span * 0.14 * sin(phase),
                                  y: size.height * origin.y + span * 0.07 * cos(2 * phase)))
        context.fill(bounds, with: .radialGradient(
            Gradient(stops: [
                .init(color: light.opacity(0.42 + 0.32 * Double(accent)), location: 0),
                .init(color: warm.opacity(0.27 + 0.15 * Double(accent)), location: 0.39),
                .init(color: cool.opacity(0.12), location: 0.72),
                .init(color: .clear, location: 1),
            ]),
            center: core, startRadius: 0, endRadius: span * (0.48 + spread * accent)
        ))

        // The accent opens the warm core while the full signal lights the outer cloud.
        if let textures {
            drawCloud(textures.outer, in: context, tint: cool,
                      at: pushed(CGPoint(x: size.width * (origin.x + 0.12) + span * 0.16 * cos(phase + 1.2),
                                         y: size.height * (origin.y + 0.13) + span * 0.15 * sin(phase + 0.7))),
                      width: span * (1.85 + 0.24 * level), height: span * 1.54,
                      angle: -24 + 19 * sin(phase), opacity: 0.50 + 0.32 * Double(level))
            drawCloud(textures.core, in: context, tint: light, at: core,
                      width: span * (1.31 + 0.47 * accent), height: span * (1.27 + 0.31 * accent),
                      angle: 18 * cos(phase), opacity: 0.56 + 0.30 * Double(accent))
            drawCloud(textures.outer, in: context, tint: warm,
                      at: pushed(CGPoint(x: size.width * (origin.x - 0.05) - span * 0.14 * cos(phase),
                                         y: size.height * (origin.y + 0.34) + span * 0.07 * sin(2 * phase))),
                      width: span * 1.73, height: span * (0.92 + 0.15 * level),
                      angle: 145 + 16 * cos(phase + 0.7), opacity: 0.29 + 0.13 * Double(level))
        }
        if let cover {
            drawWake(cover, in: context, tint: cool, lighting: lighting)
            drawHalo(cover, in: context, tint: light, outer: warm, lighting: lighting)
        }
    }

    // One transparent field spans the recap link and the pager. Its focal point
    // stays relative to the portrait even when the recap link is unavailable.
    private func drawHome(in context: GraphicsContext, size: CGSize, pageHeight: CGFloat,
                          phase: CGFloat, palette: MistPalette, lighting: Light, interaction: HomeMistInput.Frame) {
        let span = min(size.width, pageHeight)
        guard span > 0 else { return }
        let dark = scheme == .dark
        let glow = Double(lighting.glow)
        let bass = lighting.accent
        let dx = span * 0.095 * interaction.tilt.width
        let dy = span * 0.075 * interaction.tilt.height
        let sweep = interaction.pageSweep
        let travel = 1 - interaction.pageProgress
        let hue = palette.primary
        let halo = Color(hue: hue, saturation: dark ? 0.50 : 0.52, brightness: dark ? 1 : 0.95)
        let veil = Color(hue: palette.secondary, saturation: dark ? 0.80 : 0.71, brightness: dark ? 0.96 : 0.88)
        let portraitY = size.height - HomeMistInput.bleed - pageHeight * 0.56
        let center = CGPoint(x: size.width * 0.74 + span * (0.035 * sin(phase) - 0.23 * sweep) + dx * 0.6,
                             y: portraitY + span * 0.04 * cos(phase) + dy * 0.6)
        let bounds = Path(CGRect(origin: .zero, size: size))
        context.fill(bounds, with: .radialGradient(
            Gradient(stops: [
                .init(color: halo.opacity((dark ? 0.72 : 0.65) + glow * 0.23), location: 0),
                .init(color: halo.opacity((dark ? 0.41 : 0.38) + glow * 0.16), location: 0.36),
                .init(color: veil.opacity(dark ? 0.14 : 0.11), location: 0.68),
                .init(color: veil.opacity(0), location: 1)
            ]),
            center: center, startRadius: 0, endRadius: span * (0.69 + bass * 0.19 + sweep * 0.14)
        ))

        if let point = interaction.point {
            let power = interaction.strength
            context.fill(bounds, with: .radialGradient(
                Gradient(colors: [halo.opacity(0.42 * power), veil.opacity(0.23 * power), veil.opacity(0)]),
                center: point, startRadius: 0, endRadius: span * CGFloat(0.19 + 0.33 * (1 - power))
            ))
        }
        guard let textures else { return }
        drawCloud(textures.outer, in: context, tint: veil, at: center,
                  width: span * (1.65 + bass * 0.24), height: span * 1.52,
                  angle: -22 + 12 * sin(phase), opacity: (dark ? 0.30 : 0.21) + glow * 0.16)
        // A broad low-contrast wash reaches the leading edge behind the controls.
        let wash = CGPoint(x: size.width * 0.12 - dx * 0.45, y: size.height * 0.60 - dy * 0.45)
        drawCloud(textures.outer, in: context, tint: veil, at: wash,
                  width: size.width * 1.45, height: size.height * 1.32,
                  angle: 12 * cos(phase), opacity: (dark ? 0.16 : 0.13) + glow * 0.08)
        let lift = 0.045 * sin(phase) - bass * 0.055 - sweep * 0.10
        let waveCenter = CGPoint(x: size.width * (0.50 + 0.16 * travel) + dx,
                                 y: size.height * 0.49 + span * lift + dy)
        drawCloud(textures.wave, in: context, tint: veil, at: waveCenter,
                  width: size.width * 1.78, height: size.height * (1.12 + bass * 0.16),
                  angle: 4 * cos(phase) - 16 * travel,
                  opacity: (dark ? 0.50 : 0.55) + glow * 0.23 + Double(sweep) * 0.15)
        drawCloud(textures.wave, in: context, tint: halo,
                  at: CGPoint(x: waveCenter.x + dx * 0.35, y: waveCenter.y - span * 0.08 + dy * 0.35),
                  width: size.width * 1.66, height: size.height * 1.02,
                  angle: -6 + 4 * sin(phase) + 12 * travel,
                  opacity: (dark ? 0.36 : 0.39) + Double(bass) * 0.17 + Double(sweep) * 0.17)
    }

    private func drawWake(_ cover: Cover, in context: GraphicsContext, tint: Color, lighting: Light) {
        let motion = cover.displacement
        let distance = hypot(motion.dx, motion.dy)
        guard distance > 0 else { return }
        let spread = cover.width * 0.55
        let center = CGPoint(x: cover.center.x - motion.dx / distance * spread,
                             y: cover.center.y - motion.dy / distance * spread)
        drawCloud(textures?.outer, in: context, tint: tint, at: center,
                  width: cover.width * 1.32, height: cover.width * 0.56,
                  angle: atan2(motion.dy, motion.dx) * 180 / .pi,
                  opacity: Double(cover.weight * min(1, sqrt(distance / 11)) * (0.32 + 0.12 * lighting.glow)))
    }

    private func drawHalo(_ cover: Cover, in context: GraphicsContext,
                          tint: Color, outer: Color, lighting: Light) {
        let strength = Double(cover.halo * (0.42 + 0.58 * cover.weight))
        guard strength > 0 else { return }
        let spread = 0.75 + 0.12 * lighting.accent
        let radiusX = cover.rect.width * spread + 12
        let radiusY = cover.rect.height * spread + 12
        let glow = Double(lighting.glow)
        let bass = Double(lighting.accent)
        var layer = context
        layer.translateBy(x: cover.center.x, y: cover.center.y)
        layer.scaleBy(x: radiusX / radiusY, y: 1)
        let ellipse = Path(ellipseIn: CGRect(x: -radiusY, y: -radiusY, width: radiusY * 2, height: radiusY * 2))
        layer.fill(ellipse, with: .radialGradient(
            Gradient(stops: [
                .init(color: tint.opacity(strength * (0.28 + 0.27 * glow + 0.10 * bass)), location: 0),
                .init(color: tint.opacity(strength * (0.23 + 0.28 * glow + 0.11 * bass)), location: 0.58),
                .init(color: outer.opacity(strength * (0.11 + 0.16 * glow)), location: 0.79),
                .init(color: .clear, location: 1),
            ]),
            center: .zero, startRadius: 0, endRadius: radiusY
        ))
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

extension MusicMist {
    init(colors: MistPaletteTransition, animate: Bool, style: Style,
         isPlaying: Bool, meter: PlaybackAudioMeter, input: HomeMistInput) {
        self.init(colors: colors, animate: animate, style: style, audioActive: isPlaying, readLight: { active in
            guard active else { return Light() }
            let levels = meter.read(requestSamples: true)
            return Light(glow: CGFloat(levels.level), accent: CGFloat(levels.bass))
        }, input: input)
    }
}

/// Bake soft, irregular opacity once. Each animation frame only moves and tints
/// these small textures, without evaluating noise or applying a screen-sized blur.
private struct MusicMistTextures: Sendable {
    static let shared = MusicMistTextures(core: makeCloud(seed: 19), outer: makeCloud(seed: 57),
                                          wave: makeWave())

    let core: CGImage?
    let outer: CGImage?
    let wave: CGImage?

    // Cache the curved, feathered ribbon once. The leading edge stays faint
    // behind the text, and both ends fade before the texture boundary.
    private static func makeWave() -> CGImage? {
        makeTexture(side: 256) { u, v in
            let axis = -0.59 * u - 0.115 * sin(4.4 * u)
            let distance = v - axis
            let width = 0.22 + 0.07 * cos(5 * u)
            let body = exp(-pow(distance / width, 2))
            let crest = exp(-pow((distance + 0.048) / 0.036, 2))
            let taper = 1 - smooth(0.76, 1, max(abs(u), abs(v)))
            let strength = 0.32 + 0.68 * smooth(-0.4, 0.40, u)
            return (0.69 * body + 0.31 * crest) * strength * taper
        }
    }

    private static func makeCloud(seed: UInt32) -> CGImage? {
        makeTexture(side: 128) { u, v in
            let radius = hypot(u, v)
            guard radius < 1 else { return 0 }
            let warpX = u + 0.42 * (noise(2.2 * u + 5, 2.2 * v, seed: seed) - 0.5)
            let warpY = v + 0.36 * (noise(2.2 * u, 2.2 * v + 5, seed: seed) - 0.5)
            let shape = 0.61 * noise(2.4 * warpX, 2.7 * warpY, seed: seed)
                + 0.26 * noise(5.1 * warpX, 6.4 * warpY, seed: seed &+ 71)
                + 0.13 * noise(10.5 * warpX, 13.2 * warpY, seed: seed &+ 142)
            return (1 - smooth(0.13, 1, radius)) * smooth(0.16, 0.79, shape)
        }
    }

    private static func makeTexture(side: Int, opacity: (Double, Double) -> Double) -> CGImage? {
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        for y in 0..<side {
            for x in 0..<side {
                let u = Double(x) / Double(side - 1) * 2 - 1
                let v = Double(y) / Double(side - 1) * 2 - 1
                let alpha = opacity(u, v)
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
