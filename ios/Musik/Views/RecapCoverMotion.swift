import SwiftUI

struct RecapCoverLayout: Equatable {
    static let coordinateSpace = "yearRecap"
    var viewport: CGRect?
    var frames: [RecapPage: CGRect] = [:]

    func visibleFrame(for page: RecapPage) -> CGRect? {
        guard let viewport, let rect = frames[page],
              !rect.isEmpty, !rect.isInfinite,
              viewport.contains(CGPoint(x: rect.midX, y: rect.midY)) else { return nil }
        return rect
    }
}

struct RecapCoverLayoutKey: PreferenceKey {
    static let defaultValue = RecapCoverLayout()

    static func reduce(value: inout RecapCoverLayout, nextValue: () -> RecapCoverLayout) {
        let next = nextValue()
        if let viewport = next.viewport { value.viewport = viewport }
        value.frames.merge(next.frames, uniquingKeysWith: { _, latest in latest })
    }
}

extension View {
    func recapCoverFrame(for page: RecapPage) -> some View {
        background {
            GeometryReader { geometry in
                Color.clear.preference(
                    key: RecapCoverLayoutKey.self,
                    value: RecapCoverLayout(frames: [page: geometry.frame(in: .named(RecapCoverLayout.coordinateSpace))])
                )
            }
        }
    }
}

struct RecapCoverDeparture {
    let from: CGRect
    let page: RecapPage
    let requestedAt: Date

    func flight(to destination: CGRect, at date: Date) -> RecapCoverFlight? {
        // If the destination did not lay out promptly, the inline cover already has the story.
        guard date.timeIntervalSince(requestedAt) <= 0.22 else { return nil }
        return RecapCoverFlight(from: from, to: destination, page: page, startedAt: date)
    }
}

struct RecapCoverFlight: Equatable {
    static let duration = 0.64
    let from: CGRect
    let to: CGRect
    let page: RecapPage
    let startedAt: Date

    func progress(at date: Date) -> Double {
        min(1, max(0, date.timeIntervalSince(startedAt) / Self.duration))
    }

    func rect(at date: Date) -> CGRect {
        let progress = progress(at: date)
        let amount = CGFloat(RecapClock.ramp(progress))
        func mix(_ start: CGFloat, _ end: CGFloat) -> CGFloat { start + (end - start) * amount }
        return CGRect(x: mix(from.minX, to.minX), y: mix(from.minY, to.minY),
                      width: mix(from.width, to.width), height: mix(from.height, to.height))
    }

    func inlineOpacity(at date: Date) -> Double {
        0.18 + 0.82 * min(1, max(0, (progress(at: date) - 0.62) / 0.38))
    }
}

struct RecapCoverFlightView: View {
    let track: ListeningTrack
    let flight: RecapCoverFlight
    @Environment(\.scenePhase) private var scene

    var body: some View {
        GeometryReader { geometry in
            let origin = geometry.frame(in: .named(RecapCoverLayout.coordinateSpace)).origin
            TimelineView(.animation(minimumInterval: 1.0 / 60, paused: scene != .active)) { timeline in
                let progress = flight.progress(at: timeline.date)
                if progress < 1 {
                    let rect = flight.rect(at: timeline.date)
                    let landingRadius: CGFloat = flight.page == .track ? 24 : 9
                    let startRadius: CGFloat = flight.page == .track ? 9 : 24
                    let radius = landingRadius + (startRadius - landingRadius) * CGFloat(1 - RecapClock.ramp(progress))
                    ArtworkView(trackId: track.trackId, size: 640, fallback: track.title, cornerRadius: 0)
                        .frame(width: rect.width, height: rect.height)
                        .clipShape(RoundedRectangle(cornerRadius: radius))
                        .shadow(color: .black.opacity(0.25), radius: 9, y: 3)
                        .position(x: rect.midX - origin.x, y: rect.midY - origin.y)
                        .opacity(min(1, (1 - progress) / 0.26))
                }
            }
        }
        .transaction { $0.animation = nil }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

struct RecapCoverHandoff: ViewModifier {
    let flight: RecapCoverFlight?
    @Environment(\.scenePhase) private var scene

    func body(content: Content) -> some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60, paused: flight == nil || scene != .active)) { timeline in
            content.opacity(flight?.inlineOpacity(at: timeline.date) ?? 1)
        }
    }
}

struct RecapCoverDrift: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scene
    @Environment(\.recapPaused) private var paused
    @Environment(\.recapDriftClock) private var driftClock

    private static func phase(at date: Date) -> Double {
        date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 8.0) * 2 * .pi / 8.0
    }

    static func offset(at date: Date) -> CGSize {
        let phase = phase(at: date)
        return CGSize(width: 4 * sin(phase), height: 6 * cos(phase))
    }

    func body(content: Content) -> some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60, paused: reduceMotion || paused || scene != .active)) { timeline in
            let amount: Double = reduceMotion ? 0 : 1
            let date = driftClock.animationDate(timeline.date)
            let phase = Self.phase(at: date)
            let offset = Self.offset(at: date)
            content
                .scaleEffect(1 + CGFloat(amount * 0.025 * (1 + sin(phase))))
                .rotation3DEffect(.degrees(amount * 8 * sin(phase)),
                                  axis: (x: 0.16, y: 1, z: 0), perspective: 0.4)
                .rotationEffect(.degrees(amount * 1.6 * cos(phase)))
                .offset(reduceMotion ? .zero : offset)
        }
    }
}
