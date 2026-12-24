import SwiftUI

enum CollectionStyle {
    static let surface = Color(light: 0xFFFDF9, dark: 0x201A16)
    static let border = Color(light: 0xE3D6CA, dark: 0x372B23)
    static var backdrop: some View {
        EllipticalGradient(colors: [Color(light: 0xF8E2CD, dark: 0x412719), Theme.background],
                           center: .topLeading, endRadiusFraction: 0.53)
            .ignoresSafeArea()
    }

    static func duration(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds > 0 else { return "0 мин" }
        let minutes = Int(seconds / 60)
        if minutes >= 60 { return "\(minutes / 60) ч \(minutes % 60) мин" }
        return minutes == 0 ? "Меньше минуты" : "\(minutes) мин"
    }

    static func savedSummary(_ items: [SavedTrack], bytes: Int64) -> String {
        let durations = items.compactMap(\.duration).filter { $0.isFinite && $0 > 0 }
        let size = formatBytes(bytes)
        guard !durations.isEmpty else { return size }
        let total = durations.reduce(0, +)
        if durations.count < items.count && total < 60 { return size }
        let prefix = durations.count == items.count ? "" : "Минимум "
        return prefix + duration(total) + " · " + size
    }
}

extension View {
    func collectionPanel() -> some View {
        let shape = RoundedRectangle(cornerRadius: 17, style: .continuous)
        return background(CollectionStyle.surface, in: shape)
            .overlay { shape.strokeBorder(CollectionStyle.border) }
    }

    func collectionScreen(_ title: String, root: Bool = false) -> some View {
        coordinateSpace(name: "collectionScroll")
            .scrollContentBackground(.hidden)
            .background(CollectionStyle.backdrop)
            .foregroundStyle(Theme.cream)
            .tint(Theme.accentBright)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(root ? .hidden : .visible, for: .navigationBar)
            .toolbarBackground(Theme.background, for: .navigationBar)
    }

    func collectionHeaderRow() -> some View {
        listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
            .buttonStyle(.plain)
    }

    func collectionRow() -> some View {
        listRowBackground(CollectionStyle.surface)
            .listRowSeparatorTint(CollectionStyle.border)
    }

    func collectionTrackRow() -> some View {
        listRowInsets(EdgeInsets(top: 7, leading: 0, bottom: 7, trailing: 0))
            .listRowBackground(Color.clear)
    }
}

struct CollectionHeader<Action: View>: View {
    let title: String
    @ViewBuilder let action: () -> Action
    @ScaledMetric(relativeTo: .largeTitle) private var size: CGFloat = 35

    var body: some View {
        HStack(spacing: 10) {
            Text(title).font(.system(size: size, weight: .bold)).tracking(-0.055 * size)
                .foregroundStyle(Color(light: 0x261A14, dark: 0xFFF5EB))
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            action()
                .font(.system(size: 17, weight: .medium))
                .frame(width: 44, height: 44)
                .background(Color(light: 0xFFF9F2, dark: 0x3A271B), in: Circle())
                .overlay { Circle().strokeBorder(Color(light: 0xDBBDA6, dark: 0x674632)) }
                .buttonStyle(.plain)
        }
        .frame(minHeight: 60)
    }
}

struct CollectionShortcut: View {
    let icon: String
    let title: String
    let subtitle: String

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Image(systemName: icon).foregroundStyle(Theme.accentBright)
                .frame(height: 16).padding(.bottom, 3).accessibilityHidden(true)
            Text(title).font(.subheadline.weight(.semibold))
            Text(subtitle).font(.caption2).foregroundStyle(Theme.muted)
        }
        .multilineTextAlignment(.leading)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, minHeight: 58, alignment: .topLeading)
        .padding(12)
        .collectionPanel()
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

private struct CardOffset: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}

struct CollectionHero: View {
    enum Motif { case vinyl, stack, wave, broadcast, storage, hidden, server, versions, fade }
    let icon: String
    let label: String
    let title: String
    let detail: String
    var motif: Motif = .vinyl
    var linked = false
    var progress: Double? = nil
    @ScaledMetric(relativeTo: .title) private var size: CGFloat = 33
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var collapse: CGFloat = 0

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)
        VStack(alignment: .leading, spacing: 10) {
            Label(label, systemImage: icon)
                .font(.caption.weight(.semibold)).foregroundStyle(Theme.accentBright)
            Text(title).font(.display(size))
                .fixedSize(horizontal: false, vertical: true)
            HStack(alignment: .bottom) {
                VStack(alignment: .leading, spacing: 7) {
                    Text(detail).font(.caption).fixedSize(horizontal: false, vertical: true)
                    if let progress {
                        ProgressView(value: min(1, max(0, progress)))
                            .tint(Theme.accentBright).frame(width: 100)
                    }
                }
                Spacer(minLength: 0)
                if linked { Image(systemName: "arrow.up.right").accessibilityHidden(true) }
            }
            .foregroundStyle(Color(light: 0x594135, dark: 0xF4D0B4))
        }
        .multilineTextAlignment(.leading)
        .foregroundStyle(Theme.cream)
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            LinearGradient(colors: [Color(light: 0xFCE7D2, dark: 0x56341F), Color(light: 0xF9EADF, dark: 0x372418), Color(light: 0xF3E2D6, dark: 0x2B1D15)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
                .overlay(alignment: .topTrailing) {
                    artwork.frame(width: 190, height: 190)
                        .mask(LinearGradient(colors: [.clear, .white, .white.opacity(0.5)],
                                             startPoint: .leading, endPoint: .trailing))
                        .offset(x: 48, y: -25)
                        .accessibilityHidden(true)
                }
        }
        .clipShape(shape)
        .overlay { shape.strokeBorder(Color(light: 0xE3C3A8, dark: 0x775035)) }
        .contentShape(shape)
        .accessibilityElement(children: .combine)
        // Measure the unscaled bounds. The row leaves the viewport naturally without
        // changing the scroll extent or feeding its own size back into the list.
        .scaleEffect(1 - collapse * 0.14, anchor: .bottom)
        .opacity(1 - Double(collapse) * 0.65)
        .background {
            if !reduceMotion {
                GeometryReader { proxy in
                    let rect = proxy.frame(in: .named("collectionScroll"))
                    Color.clear.preference(key: CardOffset.self, value: min(1, max(0, -rect.minY / max(1, rect.height))))
                }
            }
        }
        .onPreferenceChange(CardOffset.self) { collapse = $0 }
    }

    private var artwork: some View {
        Canvas { context, _ in
            var lines = Path()
            let center = CGPoint(x: 95, y: 95)
            for i in 0..<12 {
                let d = CGFloat(i) * 7
                switch motif {
                case .vinyl, .broadcast:
                    let bounds = CGRect(x: 6 + d, y: 6 + d, width: 178 - 2*d, height: 178 - 2*d)
                    if motif == .vinyl { lines.addEllipse(in: bounds) }
                    else {
                        for start in [145.0, -35.0] {
                            var arc = Path()
                            arc.addArc(center: center, radius: 89 - d, startAngle: .degrees(start),
                                       endAngle: .degrees(start + 70), clockwise: false)
                            lines.addPath(arc)
                        }
                    }
                case .stack, .storage:
                    let rect = CGRect(x: 19, y: 26 + d, width: 142, height: 55)
                    if motif == .stack { lines.addEllipse(in: rect) }
                    else { lines.addRoundedRect(in: rect, cornerSize: CGSize(width: 18, height: 18)) }
                case .wave:
                    let height = CGFloat([12,23,38,18,53,35,65,41,20,45,24,12][i])
                    let x = 20 + d * 1.65
                    lines.move(to: CGPoint(x: x, y: 94 - height))
                    lines.addLine(to: CGPoint(x: x, y: 94 + height))
                case .hidden:
                    lines.addEllipse(in: CGRect(x: 5+d, y: 46+d/2, width: 180-2*d, height: 96-d))
                case .server:
                    lines.addRoundedRect(in: CGRect(x: 7+d, y: 7+d, width: 176-2*d, height: 176-2*d),
                                         cornerSize: CGSize(width: 12, height: 12))
                case .versions, .fade:
                    lines.move(to: CGPoint(x: 0, y: 20+d))
                    lines.addCurve(to: CGPoint(x: 155, y: 155-d),
                                   control1: CGPoint(x: 82, y: 20+d), control2: CGPoint(x: 74, y: 155-d))
                    if motif == .fade {
                        lines.move(to: CGPoint(x: 0, y: 155-d))
                        lines.addLine(to: CGPoint(x: 155, y: 20+d))
                    }
                }
            }
            context.stroke(lines, with: .color(Color(light: 0xB65F23, dark: 0xFFAE6C).opacity(0.34)),
                           style: StrokeStyle(lineWidth: motif == .wave ? 5 : 1, lineCap: .round))
        }
    }
}
