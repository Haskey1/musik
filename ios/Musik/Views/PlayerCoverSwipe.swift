import SwiftUI
import UIKit

enum CoverSwipeDirection: Equatable {
    case next, previous

    static func horizontal(_ intent: CGPoint) -> Bool {
        abs(intent.x) > abs(intent.y) * 1.25
    }

    static func resolve(delta: CGFloat, velocity: CGFloat, threshold: CGFloat) -> Self? {
        // A short flick still needs real travel. Reversing at release can cancel it.
        guard abs(delta) >= 16 else { return nil }
        let projection = delta + min(600, max(-600, velocity)) * 0.14
        guard abs(projection) >= threshold, (projection < 0) == (delta < 0) else { return nil }
        return projection < 0 ? .next : .previous
    }

    var entryOffset: CGFloat { self == .next ? 34 : -34 }
}

struct PlayerSwipe: ViewModifier {
    @EnvironmentObject var player: PlayerController
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var phase
    var threshold: CGFloat = 90
    var onTap: (() -> Void)? = nil

    @State private var offset: CGFloat = 0
    @State private var entryOffset: CGFloat = 0
    @State private var entryTrigger = 0
    @State private var gestureOccurrence: Int?
    @State private var pending: (direction: CoverSwipeDirection, occurrence: Int)?

    func body(content: Content) -> some View {
        // Only the artwork/metadata moves. Keep the gesture surface stationary.
        content
            .keyframeAnimator(initialValue: CGFloat.zero, trigger: entryTrigger) { view, x in
                view.offset(x: reduceMotion ? 0 : x)
            } keyframes: { _ in
                MoveKeyframe(entryOffset)
                SpringKeyframe(CGFloat.zero, duration: 0.34, spring: Spring(duration: 0.34, bounce: 0.04))
            }
            .offset(x: reduceMotion ? 0 : offset)
            .overlay {
                PlayerPanSurface(onTap: onTap, canPan: { !player.busy && phase == .active },
                                 onBegin: { gestureOccurrence = player.trackOccurrence },
                                 onMotion: motion, onEnd: finish)
                    .accessibilityHidden(true)
            }
            .onChange(of: player.trackOccurrence) { occurrence in
                gestureOccurrence = nil
                let direction = pending.flatMap { $0.occurrence != occurrence ? $0.direction : nil }
                pending = nil
                guard !reduceMotion, let direction else {
                    reset()
                    return
                }
                withTransaction(Transaction(animation: nil)) { offset = 0 }
                entryOffset = direction.entryOffset
                entryTrigger += 1
            }
            .onChange(of: player.busy) { busy in
                if !busy, pending?.occurrence == player.trackOccurrence { pending = nil }
            }
            .onChange(of: reduceMotion) { _ in reset() }
            .onChange(of: phase) { scene in
                guard scene != .active else { return }
                gestureOccurrence = nil
                pending = nil
                withTransaction(Transaction(animation: nil)) { offset = 0 }
            }
    }

    private func motion(_ x: CGFloat, _ point: CGFloat) {
        guard gestureOccurrence == player.trackOccurrence, !player.busy, !reduceMotion else { return }
        withTransaction(Transaction(animation: nil)) {
            offset = x / (1 + abs(x) / 160)
        }
    }

    private func finish(_ travel: CGFloat?, _ velocity: CGFloat, _ point: CGFloat) {
        let start = gestureOccurrence
        gestureOccurrence = nil
        guard let travel, start == player.trackOccurrence,
              let direction = CoverSwipeDirection.resolve(delta: travel, velocity: velocity, threshold: threshold)
        else { reset(); return }
        let occurrence = player.trackOccurrence
        pending = (direction, occurrence)
        if !player.userNavigate(previous: direction == .previous, requiresDestination: true) {
            pending = nil
        } else if !player.busy && player.trackOccurrence == occurrence {
            // Previous may simply restart this occurrence.
            pending = nil
        }
        // Keep a visible cover while the server is deciding.
        reset()
    }

    private func reset() {
        withAnimation(reduceMotion ? nil : .spring(response: 0.34, dampingFraction: 0.87)) {
            offset = 0
        }
    }
}

/// A horizontal pan for cover gestures and scrubbing. Vertical pans fail early,
/// leaving scroll and interactive sheet dismissal to UIKit.
struct PlayerPanSurface: UIViewRepresentable {
    var onTap: (() -> Void)? = nil
    var onLocationTap: ((CGFloat) -> Void)? = nil
    var canPan: () -> Bool = { true }
    var onBegin: () -> Void = {}
    let onMotion: (CGFloat, CGFloat) -> Void
    let onEnd: (CGFloat?, CGFloat, CGFloat) -> Void

    func makeUIView(context: Context) -> Surface { Surface(frame: .zero) }

    func updateUIView(_ view: Surface, context: Context) {
        view.onTap = onTap
        view.onLocationTap = onLocationTap
        view.canPan = canPan
        view.onBegin = onBegin
        view.onMotion = onMotion
        view.onEnd = onEnd
    }

    final class Surface: UIView, UIGestureRecognizerDelegate {
        var onTap: (() -> Void)? { didSet { updateTap() } }
        var onLocationTap: ((CGFloat) -> Void)? { didSet { updateTap() } }
        var canPan: () -> Bool = { true }
        var onBegin: (() -> Void)?
        var onMotion: ((CGFloat, CGFloat) -> Void)?
        var onEnd: ((CGFloat?, CGFloat, CGFloat) -> Void)?
        private let tap = UITapGestureRecognizer()
        private lazy var pan = UIPanGestureRecognizer(target: self, action: #selector(panned(_:)))

        override init(frame: CGRect) {
            super.init(frame: frame)
            backgroundColor = .clear
            pan.maximumNumberOfTouches = 1
            pan.delegate = self
            addGestureRecognizer(pan)
            tap.isEnabled = false
            tap.addTarget(self, action: #selector(tapped))
            tap.delegate = self
            tap.require(toFail: pan)
            addGestureRecognizer(tap)
        }

        required init?(coder: NSCoder) { return nil }

        private func updateTap() { tap.isEnabled = onTap != nil || onLocationTap != nil }

        override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            if gestureRecognizer === tap { return onTap != nil || onLocationTap != nil }
            guard gestureRecognizer === pan, canPan() else { return false }
            let velocity = pan.velocity(in: self)
            return CoverSwipeDirection.horizontal(velocity == .zero ? pan.translation(in: self) : velocity)
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
            guard gestureRecognizer === pan, other is UIPanGestureRecognizer,
                  let ancestor = other.view else { return false }
            return ancestor !== self && isDescendant(of: ancestor)
        }

        @objc private func tapped() {
            if let onLocationTap { onLocationTap(tap.location(in: self).x) } else { onTap?() }
        }

        @objc private func panned(_ pan: UIPanGestureRecognizer) {
            let point = pan.location(in: self).x
            let travel = pan.translation(in: self).x
            switch pan.state {
            case .began:
                onBegin?()
                onMotion?(travel, point)
            case .changed: onMotion?(travel, point)
            case .ended: onEnd?(travel, pan.velocity(in: self).x, point)
            case .cancelled, .failed: onEnd?(nil, 0, point)
            default: break
            }
        }
    }
}
