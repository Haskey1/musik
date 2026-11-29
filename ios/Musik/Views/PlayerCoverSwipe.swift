import SwiftUI
import UIKit

struct PlayerSwipe: ViewModifier {
    @EnvironmentObject var player: PlayerController
    var threshold: CGFloat = 90
    var onTap: (() -> Void)? = nil
    var onDismiss: (() -> Void)? = nil

    @State private var horizontalOffset: CGFloat = 0

    func body(content: Content) -> some View {
        content
            .overlay {
                PlayerPanSurface(threshold: threshold, onTap: onTap, allowsDismiss: onDismiss != nil,
                                 onOffset: { horizontalOffset = $0 }, onFinish: finish)
                    .accessibilityHidden(true)
            }
            .offset(x: horizontalOffset)
            .opacity(1 - min(abs(horizontalOffset) / 360, 0.35))
    }

    private func finish(_ action: PlayerPanSurface.Action?) {
        withAnimation(.spring(response: 0.35, dampingFraction: 0.75)) {
            horizontalOffset = 0
        }
        switch action {
        case .next:
            guard !player.busy else { return }
            Haptics.tap()
            player.skip()
        case .previous:
            guard !player.busy else { return }
            Haptics.tap()
            player.back()
        case .dismiss:
            onDismiss?()
        case nil:
            break
        }
    }
}

struct PlayerPanSurface: UIViewRepresentable {
    enum Action {
        case next, previous, dismiss
    }

    let threshold: CGFloat
    let onTap: (() -> Void)?
    let allowsDismiss: Bool
    let onOffset: (CGFloat) -> Void
    let onFinish: (Action?) -> Void

    func makeUIView(context: Context) -> Surface {
        Surface(frame: .zero)
    }

    func updateUIView(_ view: Surface, context: Context) {
        view.threshold = threshold
        view.onTap = onTap
        view.allowsDismiss = allowsDismiss
        view.onOffset = onOffset
        view.onFinish = onFinish
    }

    final class Surface: UIView, UIGestureRecognizerDelegate {
        var threshold: CGFloat = 90
        var onTap: (() -> Void)? { didSet { tap.isEnabled = onTap != nil } }
        var allowsDismiss = false
        var onOffset: ((CGFloat) -> Void)?
        var onFinish: ((Action?) -> Void)?
        private let tap = UITapGestureRecognizer()
        private var horizontal = false

        override init(frame: CGRect) {
            super.init(frame: frame)
            backgroundColor = .clear
            let pan = UIPanGestureRecognizer(target: self, action: #selector(panned(_:)))
            pan.maximumNumberOfTouches = 1
            pan.delegate = self
            addGestureRecognizer(pan)
            tap.isEnabled = false
            tap.addTarget(self, action: #selector(tapped))
            tap.require(toFail: pan)
            addGestureRecognizer(tap)
        }

        required init?(coder: NSCoder) {
            return nil
        }

        override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            if gestureRecognizer === tap { return onTap != nil }
            guard let pan = gestureRecognizer as? UIPanGestureRecognizer else {
                return super.gestureRecognizerShouldBegin(gestureRecognizer)
            }
            let velocity = pan.velocity(in: window)
            let movement = velocity == .zero ? pan.translation(in: window) : velocity
            horizontal = abs(movement.x) > abs(movement.y)
            return horizontal || (allowsDismiss && movement.y > 0)
        }

        // Only pans that compete for the same touch in this area wait for this pan.
        // An upward drag fails above and lets the enclosing scroll view take over.
        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldBeRequiredToFailBy other: UIGestureRecognizer
        ) -> Bool {
            guard gestureRecognizer is UIPanGestureRecognizer, other is UIPanGestureRecognizer,
                  let ancestor = other.view else { return false }
            return ancestor !== self && isDescendant(of: ancestor)
        }

        @objc private func tapped() { onTap?() }

        @objc private func panned(_ pan: UIPanGestureRecognizer) {
            let delta = pan.translation(in: window)
            switch pan.state {
            case .began, .changed:
                if horizontal { onOffset?(delta.x * 0.6) }
            case .ended:
                let velocity = pan.velocity(in: window)
                if horizontal {
                    let projected = delta.x + velocity.x * 0.15
                    if projected < -threshold {
                        onFinish?(.next)
                    } else if projected > threshold {
                        onFinish?(.previous)
                    } else {
                        onFinish?(nil)
                    }
                } else {
                    let dismiss = delta.y >= 55 || (delta.y >= 20 && velocity.y >= 550)
                    onFinish?(dismiss ? .dismiss : nil)
                }
            case .cancelled, .failed:
                onFinish?(nil)
            default:
                break
            }
        }
    }
}
