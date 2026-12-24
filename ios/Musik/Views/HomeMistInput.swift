import CoreMotion
import SwiftUI

/// Read by the mist timeline only. Sensor samples never invalidate the home screen.
@MainActor
final class HomeMistInput: ObservableObject {
    struct Frame {
        var tilt: CGSize = .zero
        var point: CGPoint?
        var strength: Double = 0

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
    private var tilt = CGSize.zero
    private var touch: (point: CGPoint, time: Date)?
    private var active = false

    func setActive(_ enabled: Bool) {
        guard active != enabled else { return }
        active = enabled
        if enabled {
            guard motion.isDeviceMotionAvailable else { return }
            motion.deviceMotionUpdateInterval = 1.0 / 30
            motion.startDeviceMotionUpdates()
        } else {
            motion.stopDeviceMotionUpdates()
            reference = nil
            tilt = .zero
            touch = nil
        }
    }

    func respond(at point: CGPoint, time: Date = Date()) {
        guard active else { return }
        touch = (point, time)
    }

    func frame(at date: Date) -> Frame {
        guard active else { return Frame() }
        if let g = motion.deviceMotion?.gravity {
            let current = CGPoint(x: g.x, y: atan2(g.z, hypot(g.x, g.y)))
            let origin = reference ?? current
            reference = origin
            let target = Frame.target(from: origin, to: current)
            tilt.width += (target.width - tilt.width) * 0.22
            tilt.height += (target.height - tilt.height) * 0.22
        }
        var result = Frame(tilt: tilt)
        if let touch {
            result.strength = Frame.touchStrength(after: date.timeIntervalSince(touch.time))
            if result.strength > 0 { result.point = touch.point }
            else { self.touch = nil }
        }
        return result
    }
}
