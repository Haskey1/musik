import SwiftUI

private struct RecapPauseKey: EnvironmentKey {
    static let defaultValue = false
}

private struct RecapDriftClockKey: EnvironmentKey {
    static let defaultValue = RecapClock(now: Date(timeIntervalSinceReferenceDate: 0))
}

extension EnvironmentValues {
    var recapDriftClock: RecapClock {
        get { self[RecapDriftClockKey.self] }
        set { self[RecapDriftClockKey.self] = newValue }
    }

    var recapPaused: Bool {
        get { self[RecapPauseKey.self] }
        set { self[RecapPauseKey.self] = newValue }
    }
}

/// Each visual owns its time origin. Holding the story freezes its phase, so
/// releasing it does not jump ahead by the duration of the hold.
struct RecapClock {
    private var start: Date
    private var frozen: Date?

    init(now: Date = Date()) { start = now }

    mutating func pause(_ value: Bool, at now: Date) {
        if value, frozen == nil { frozen = now }
        if !value, let frozen {
            start.addTimeInterval(now.timeIntervalSince(frozen))
            self.frozen = nil
        }
    }

    func elapsed(_ now: Date) -> Double {
        max(0, (frozen ?? now).timeIntervalSince(start))
    }

    func animationDate(_ now: Date) -> Date {
        Date(timeIntervalSinceReferenceDate: elapsed(now))
    }

    static func ramp(_ x: Double) -> Double {
        let v = min(1, max(0, x))
        return v * v * (3 - 2 * v)
    }
}

struct RecapTimeline<Content: View>: View {
    @Environment(\.recapPaused) private var paused
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var clock = RecapClock()
    var frameRate: Double = 30
    @ViewBuilder let content: (Double) -> Content

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / frameRate, paused: paused || reduced)) { frame in
            content(reduced ? 10 : clock.elapsed(frame.date))
        }
        .onAppear { clock.pause(paused, at: Date()) }
        .onChange(of: paused) { clock.pause($0, at: Date()) }
    }
}

struct RecapMosaic: View {
    let tracks: [ListeningTrack]
    @Environment(\.accessibilityReduceMotion) private var reduced

    // Start in the middle and fan out. The slight irregularity prevents
    // adjacent tiles in the same ring from all appearing at once.
    static func arrival(x: Int, y: Int, radius: Double, time: Double) -> Double {
        let distance = hypot(Double(x), Double(y))
        let jitter = Double(abs(17 * x + 23 * y) % 11) * 0.045
        let delay = 6.3 * distance / max(1, radius) + jitter
        return RecapClock.ramp((time - delay) / 0.95)
    }

    var body: some View {
        RecapTimeline { time in
            Canvas { context, size in
                guard !tracks.isEmpty, size.width > 0, size.height > 0 else { return }
                let unit = min(size.width, size.height) / 4.7
                let nx = Int(ceil(size.width / (2 * unit))) + 1
                let ny = Int(ceil(size.height / (2 * unit))) + 1
                let radius = hypot(Double(nx - 1), Double(ny - 1))
                let zoom = 1.04 + 1.6 * pow(max(0, 1 - time / 9), 2)
                context.translateBy(x: size.width / 2, y: size.height * 0.45)
                context.rotate(by: .degrees(-7 + 4 * RecapClock.ramp(time / 9)))
                context.scaleBy(x: zoom, y: zoom)
                let artwork = tracks.indices.map { context.resolveSymbol(id: $0) }
                for y in -ny...ny {
                    for x in -nx...nx {
                        let phase = Self.arrival(x: x, y: y, radius: radius, time: time)
                        guard phase > 0 else { continue }
                        let i = ((y + ny) * (2 * nx + 1) + x + nx) % tracks.count
                        guard let art = artwork[i] else { continue }
                        let slide = reduced ? 0 : 0.13 * sin(time * 0.68 + Double(y))
                        let scale = (unit - 4) / 128 * CGFloat(0.32 + 0.68 * phase)
                        var tile = context
                        tile.opacity = phase
                        tile.translateBy(x: (CGFloat(x) + slide) * unit, y: (CGFloat(y) + 0.42 * (1 - phase)) * unit)
                        tile.rotate(by: .degrees((1 - phase) * (y.isMultiple(of: 2) ? -16 : 16)))
                        tile.scaleBy(x: scale, y: scale)
                        tile.draw(art, at: .zero)
                    }
                }
            } symbols: {
                // Resolve each distinct artwork once even when the small
                // listening history needs several copies to fill the screen.
                ForEach(Array(tracks.enumerated()), id: \.offset) { i, t in
                    ArtworkView(trackId: t.id, size: 256, fallback: t.title, cornerRadius: 12)
                        .frame(width: 128, height: 128).tag(i)
                }
            }
        }
        .clipped().allowsHitTesting(false).accessibilityHidden(true)
    }
}

/// A flowing set of strands, a constellation, or a slowly rotating record.
/// The decoration sits behind the music and never captures gestures.
struct RecapIllustration: View {
    let page: RecapPage
    let time: Double

    var body: some View {
        Canvas { context, size in
            let w = size.width, h = size.height
            let center = CGPoint(x: w * 0.5, y: h * 0.45)
            switch page {
            case .dna:
                for band in 0..<3 {
                    let color = Color(hue: 0.51 + Double(band) * 0.14, saturation: 0.68, brightness: 1)
                    for line in 0..<11 {
                        var strand = Path()
                        for n in 0...72 {
                            let u = Double(n) / 72
                            let phase = time * 1.1 + Double(band) * 2.094 + Double(line) * 0.05
                            let wave = sin(8 * u + phase) * (1 - RecapClock.ramp((time - 4) / 5) * 0.76)
                            let point = CGPoint(x: u * w, y: center.y + h * 0.23 * wave)
                            if n == 0 { strand.move(to: point) } else { strand.addLine(to: point) }
                        }
                        context.stroke(strand, with: .color(color.opacity(0.28)), lineWidth: 1.4)
                    }
                }
            case .surprise, .character, .welcome:
                let spread = min(w, h) * 0.49
                for n in 0..<88 {
                    let angle = Double(n) * 2.39996 + time * 0.16
                    let r = sqrt(Double(n) / 88) * spread * RecapClock.ramp(time / 2.2)
                    let x = center.x + cos(angle) * r
                    let y = center.y + sin(angle) * r * 1.28
                    let pulse = 0.5 + 0.5 * sin(time * 2.2 + angle)
                    let dot = CGRect(x: x, y: y, width: 2 + pulse * 4, height: 2 + pulse * 4)
                    context.fill(Path(ellipseIn: dot), with: .color(page.accent.opacity(0.25 + 0.65 * pulse)))
                }
                if page == .surprise {
                    let t = RecapClock.ramp((time - 0.6) / 3.5)
                    let x = center.x + w * 0.36 * t
                    let y = center.y - h * 0.27 * t
                    for i in 0...3 {
                        let r = 6 + Double(i) * (6 + 2 * sin(time * 3))
                        let rect = CGRect(x: x-r, y: y-r, width: 2*r, height: 2*r)
                        context.fill(Path(ellipseIn: rect), with: .color(.white.opacity(i == 0 ? 1 : 0.15)))
                    }
                }
            case .album, .track, .artist, .first, .day, .companion, .finish, .goodbye, .intro, .time:
                let base = min(w,h) * 0.34
                context.translateBy(x: center.x, y: center.y)
                for i in 0..<14 {
                    let n = Double(i)
                    let r = base * (0.8 + n * 0.072 + 0.07 * sin(time * 1.35 - n * 0.27))
                    let start = n * 0.22 + time * (0.14 + n * 0.018)
                    var ring = Path()
                    ring.addArc(center: .zero, radius: r, startAngle: .radians(start),
                                endAngle: .radians(start + 4.5), clockwise: false)
                    context.stroke(ring, with: .color(page.accent.opacity(0.19 * RecapClock.ramp(time - 0.08*n))), lineWidth: 1.25)
                }
            default: break
            }
        }
        .accessibilityHidden(true).allowsHitTesting(false)
    }
}

struct RecapSecondChance: View {
    let skips: Int

    var body: some View {
        RecapTimeline { seconds in
            HStack(spacing: 10) {
                ForEach(0..<3, id: \.self) { i in
                    let stage = RecapClock.ramp((seconds - 0.6 - Double(i)*1.55) / 0.7)
                    if i != 0 {
                        Capsule().fill(Theme.cream.opacity(0.55)).frame(width: 22, height: 2)
                            .scaleEffect(x: stage, y: 1, anchor: .leading)
                    }
                    VStack(spacing: 6) {
                        Image(systemName: ["forward.end.fill","checkmark.circle.fill","heart.fill"][i])
                            .font(.title2).foregroundStyle(i == 2 ? Color.pink : Theme.cream)
                            .scaleEffect(0.67 + 0.33 * stage + 0.24 * sin(stage * .pi))
                        Text(["×\(skips)", "До конца", "В любимых"][i]).font(.caption.bold())
                    }.opacity(0.12 + stage * 0.88)
                }
            }
        }
    }
}

struct RecapCarousel: View {
    let tracks: [ListeningTrack]
    let side: CGFloat

    var body: some View {
        RecapTimeline(frameRate: 60) { seconds in
            ZStack {
                ForEach(Array(tracks.enumerated()), id: \.offset) { i, t in
                    card(t, index: i, seconds: seconds)
                }
            }
            .frame(width: side * 2.15, height: side * 1.22)
        }
        .accessibilityHidden(true)
    }

    private func card(_ t: ListeningTrack, index: Int, seconds: Double) -> some View {
        let angle = Double(index) * 2 * .pi / Double(max(1, tracks.count)) - seconds * 0.62
        let depth = tracks.count == 1 ? 1.0 : (1 + cos(angle)) / 2
        let x = tracks.count == 1 ? 0.0 : sin(angle)
        return ArtworkView(trackId: t.id, size: 256, fallback: t.title, cornerRadius: 16)
            .frame(width: side, height: side)
            .shadow(color: .black.opacity(0.5), radius: 9, y: 7)
            .scaleEffect(0.64 + 0.36 * depth)
            .rotation3DEffect(.degrees(-x * 26), axis: (x: 0, y: 1, z: 0))
            .offset(x: side * 0.61 * x, y: side * 0.17 * (depth - 0.5))
            .opacity(0.35 + depth * 0.65)
            .zIndex(depth)
    }
}
