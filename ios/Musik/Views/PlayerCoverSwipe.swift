import SwiftUI
import UIKit

struct PlayerCoverSwipe: ViewModifier {
    @EnvironmentObject var player: PlayerController
    let onDismiss: () -> Void

    @State private var horizontalOffset: CGFloat = 0

    func body(content: Content) -> some View {
        content
            .overlay {
                CoverPanSurface(onOffset: { horizontalOffset = $0 }, onFinish: finish)
                    .accessibilityHidden(true)
            }
            .offset(x: horizontalOffset)
            .opacity(1 - min(abs(horizontalOffset) / 360, 0.35))
    }

    private func finish(_ action: CoverPanSurface.Action?) {
        withAnimation(.spring(response: 0.35, dampingFraction: 0.75)) {
            horizontalOffset = 0
        }
        switch action {
        case .next:
            Haptics.tap()
            player.skip()
        case .previous:
            Haptics.tap()
            player.back()
        case .dismiss:
            onDismiss()
        case nil:
            break
        }
    }
}

private struct CoverPanSurface: UIViewRepresentable {
    enum Action {
        case next, previous, dismiss
    }

    let onOffset: (CGFloat) -> Void
    let onFinish: (Action?) -> Void

    func makeUIView(context: Context) -> Surface {
        Surface(frame: .zero)
    }

    func updateUIView(_ view: Surface, context: Context) {
        view.onOffset = onOffset
        view.onFinish = onFinish
    }

    final class Surface: UIView, UIGestureRecognizerDelegate {
        var onOffset: ((CGFloat) -> Void)?
        var onFinish: ((Action?) -> Void)?
        private var horizontal = false

        override init(frame: CGRect) {
            super.init(frame: frame)
            backgroundColor = .clear
            let pan = UIPanGestureRecognizer(target: self, action: #selector(panned(_:)))
            pan.maximumNumberOfTouches = 1
            pan.delegate = self
            addGestureRecognizer(pan)
        }

        required init?(coder: NSCoder) {
            return nil
        }

        override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let pan = gestureRecognizer as? UIPanGestureRecognizer else { return false }
            let velocity = pan.velocity(in: window)
            let movement = velocity == .zero ? pan.translation(in: window) : velocity
            horizontal = abs(movement.x) > abs(movement.y)
            return horizontal || movement.y > 0
        }

        // Only pans that compete for the same touch on the cover wait for this pan.
        // An upward drag fails above and lets the enclosing scroll view take over.
        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldBeRequiredToFailBy other: UIGestureRecognizer
        ) -> Bool {
            guard other is UIPanGestureRecognizer, let ancestor = other.view else { return false }
            return ancestor !== self && isDescendant(of: ancestor)
        }

        @objc private func panned(_ pan: UIPanGestureRecognizer) {
            let delta = pan.translation(in: window)
            switch pan.state {
            case .began, .changed:
                if horizontal { onOffset?(delta.x * 0.6) }
            case .ended:
                let velocity = pan.velocity(in: window)
                if horizontal {
                    let projected = delta.x + velocity.x * 0.15
                    if projected < -90 {
                        onFinish?(.next)
                    } else if projected > 90 {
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
