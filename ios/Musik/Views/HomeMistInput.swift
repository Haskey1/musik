import CoreMotion
import SwiftUI

/// Only the portrait observes tilt updates. The mist samples the same values on its timeline.
@MainActor
final class HomeMistInput: ObservableObject {
    final class PortraitMotion: ObservableObject {
        @Published fileprivate(set) var tilt = CGSize.zero
    }

    let portrait = PortraitMotion()
    var pageProgress: CGFloat = 1
    nonisolated static let bleed: CGFloat = 56

    struct Frame {
        var tilt: CGSize = .zero
        var point: CGPoint?
        var strength: Double = 0
        var pageProgress: CGFloat = 1

        var pageSweep: CGFloat { 4 * pageProgress * (1 - pageProgress) }

        static func progress(offset: CGFloat, pageWidth: CGFloat) -> CGFloat {
            guard pageWidth > 0 else { return 1 }
            return min(1, max(0, offset / pageWidth))
        }

        static func portraitOffset(tilt: CGSize, span: CGFloat) -> CGSize {
            CGSize(width: span * 0.036 * tilt.width, height: span * 0.028 * tilt.height)
        }

        static func touchStrength(after seconds: TimeInterval) -> Double {
            let remaining = 1 - min(1, max(0, seconds / 0.85))
            return remaining * remaining
        }

        static func target(from origin: CGPoint, to current: CGPoint) -> CGSize {
            let delta = current.y - origin.y
            return CGSize(width: min(1, max(-1, (current.x - origin.x) * 2.6)),
                          height: min(1, max(-1, atan2(sin(delta), cos(delta)) * 1.8)))
        }
    }

    private let motion = CMMotionManager()
    private var reference: CGPoint?
    private var touch: (point: CGPoint, time: Date)?
    private var active = false

    func setActive(_ enabled: Bool) {
        guard active != enabled else { return }
        active = enabled
        if enabled {
            guard motion.isDeviceMotionAvailable else { return }
            motion.deviceMotionUpdateInterval = 1.0 / 30
            motion.startDeviceMotionUpdates(to: .main) { [weak self] sample, _ in
                guard let g = sample?.gravity else { return }
                let current = CGPoint(x: g.x, y: atan2(g.z, hypot(g.x, g.y)))
                MainActor.assumeIsolated { self?.updateTilt(current) }
            }
        } else {
            motion.stopDeviceMotionUpdates()
            reference = nil
            // Hold the last position behind the sheet during the system zoom.
            // Recentring resumes through the same low-pass filter on return.
            touch = nil
        }
    }

    func respond(at point: CGPoint, time: Date = Date()) {
        guard active else { return }
        touch = (CGPoint(x: point.x, y: point.y + Self.bleed), time)
    }

    private func updateTilt(_ current: CGPoint) {
        guard active else { return }
        let origin = reference ?? current
        reference = origin
        let target = Frame.target(from: origin, to: current)
        let old = portrait.tilt
        let next = CGSize(width: old.width + (target.width - old.width) * 0.22,
                          height: old.height + (target.height - old.height) * 0.22)
        if abs(next.width - old.width) + abs(next.height - old.height) > 0.001 {
            portrait.tilt = next
        }
    }

    func frame(at date: Date) -> Frame {
        var result = Frame(tilt: portrait.tilt, pageProgress: pageProgress)
        if let touch {
            result.strength = Frame.touchStrength(after: date.timeIntervalSince(touch.time))
            if result.strength > 0 { result.point = touch.point }
            else { self.touch = nil }
        }
        return result
    }
}
