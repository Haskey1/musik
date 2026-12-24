import SwiftUI
import UIKit

/// Dynamic colors also resolve in UIKit bar appearances.
enum Theme {
    static let background = Color(light: 0xFAF7F2, dark: 0x191512)
    static let surface = Color(light: 0xFFFDFA, dark: 0x171310)
    static let surfaceHigh = Color(light: 0xF1E9E0, dark: 0x241C17)
    static let panel = Color(light: 0xF6EDE4, dark: 0x2B201A)
    static let accent = Color(light: 0x963E0B, dark: 0xF1772D)
    static let accentBright = Color(light: 0x883708, dark: 0xFF9A55)
    static let cream = Color(light: 0x261A14, dark: 0xF6E9DC)
    static let onAccent = Color(light: 0xFFFFFF, dark: 0x16100D)
    static let playerLabel = Color(light: 0x211711, dark: 0xFFFFFF)
    static let glass = Color(light: 0xFFFFFF, dark: 0x000000)
    static let teal = Color(hex: 0x678A70)
    static let muted = Color(light: 0x62544B, dark: 0xB7A69A)
    /// Liked heart: a warm scarlet that sits next to the orange accent.
    static let love = Color(hex: 0xF0453A)

    static var backdrop: some View {
        ZStack {
            background
            HazeTexture().opacity(0.14)
            RadialGradient(colors: [accent.opacity(0.13), .clear], center: .topLeading,
                           startRadius: 8, endRadius: 440)
            RadialGradient(colors: [teal.opacity(0.09), .clear], center: .bottomTrailing,
                           startRadius: 8, endRadius: 520)
            LinearGradient(colors: [.clear, Color(light: 0xFFFFFF, dark: 0x000000).opacity(0.32)],
                           startPoint: .top, endPoint: .bottom)
        }
        .ignoresSafeArea()
    }

    static func placeholder(for seed: Int) -> [Color] {
        let palettes: [[Color]] = [
            [Color(hex: 0x6B3A1F), Color(hex: 0x2A1810)],
            [Color(hex: 0x2F5C50), Color(hex: 0x14221E)],
            [Color(hex: 0x7A4A2A), Color(hex: 0x3D2215)],
            [Color(hex: 0x3B3050), Color(hex: 0x1A1524)],
        ]
        return palettes[abs(seed) % palettes.count]
    }
}

/// Deterministic translucent wisps give the gradients a soft smoky texture.
struct HazeTexture: View {
    var body: some View {
        Canvas { context, size in
            context.addFilter(.blur(radius: 28))
            for i in 0..<18 {
                let x = CGFloat((i * 73) % 101) / 100 * size.width
                let y = CGFloat((i * 47) % 103) / 102 * size.height
                let rect = CGRect(x: x - size.width * 0.35, y: y,
                                  width: size.width * 0.8, height: size.height * 0.13)
                context.fill(Path(ellipseIn: rect), with: .color(.white.opacity(0.22)))
            }
        }
        .allowsHitTesting(false)
    }
}

struct WarmCardModifier: ViewModifier {
    var radius: CGFloat = 24
    var padding: CGFloat = 16

    func body(content: Content) -> some View {
        content
            .padding(padding)
            .background(Theme.surface.opacity(0.9), in: RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous)
                .stroke(Color.white.opacity(0.075)))
    }
}

extension View {
    /// Fade only the moving artwork. Controls and labels keep their full opacity.
    func homeMistEdges() -> some View {
        let sides = Gradient(stops: [
            .init(color: .clear, location: 0),
            .init(color: .white, location: 0.12),
            .init(color: .white, location: 0.84),
            .init(color: .clear, location: 1)
        ])
        return overlay { LightMistWash() }
        .mask {
            LinearGradient(gradient: sides, startPoint: .leading, endPoint: .trailing)
                .mask(LinearGradient(gradient: sides, startPoint: .top, endPoint: .bottom))
        }
        .allowsHitTesting(false)
    }

    func warmCard(radius: CGFloat = 24, padding: CGFloat = 16) -> some View {
        modifier(WarmCardModifier(radius: radius, padding: padding))
    }
}

private struct LightMistWash: View {
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        if scheme == .light {
            LinearGradient(colors: [Theme.background.opacity(0.94), Theme.background.opacity(0.8),
                                    Theme.background.opacity(0.32)],
                           startPoint: .leading, endPoint: .trailing)
        }
    }
}

extension Color {
    init(light: UInt32, dark: UInt32) {
        self.init(uiColor: UIColor { traits in
            let hex = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(red: CGFloat((hex >> 16) & 255) / 255,
                           green: CGFloat((hex >> 8) & 255) / 255,
                           blue: CGFloat(hex & 255) / 255, alpha: 1)
        })
    }

    init(hex: UInt32) {
        self.init(.sRGB,
                  red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255,
                  opacity: 1)
    }
}

private struct MusikDisplay: ViewModifier {
    @ScaledMetric private var size: CGFloat

    init(size: CGFloat) { _size = ScaledMetric(wrappedValue: size, relativeTo: .largeTitle) }
    func body(content: Content) -> some View { content.font(.display(size)) }
}

extension View {
    func musikDisplay(_ size: CGFloat) -> some View { modifier(MusikDisplay(size: size)) }

    func tapTarget() -> some View {
        frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
    }
}

extension Font {
    static func display(_ size: CGFloat) -> Font { .system(size: size, weight: .heavy, design: .rounded) }
}

struct PrimaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            .background(
                LinearGradient(colors: [Theme.accentBright, Theme.accent], startPoint: .topLeading, endPoint: .bottomTrailing),
                in: Capsule()
            )
            .foregroundStyle(Theme.onAccent)
            .tapTarget()
            .opacity(configuration.isPressed ? 0.8 : 1)
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
    }
}

struct ChipButtonStyle: ButtonStyle {
    var active = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.semibold))
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(active ? Theme.accent.opacity(0.22) : Theme.surfaceHigh, in: Capsule())
            .overlay(Capsule().stroke(active ? Theme.accent : Color.white.opacity(0.08)))
            .foregroundStyle(active ? Theme.accentBright : .primary)
            .tapTarget()
            .opacity(configuration.isPressed ? 0.75 : 1)
    }
}
