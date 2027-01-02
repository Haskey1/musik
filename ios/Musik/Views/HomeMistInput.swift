import CoreMotion
import SwiftUI

/// Only the portrait observes tilt. Publish changes of cadence, never every scroll offset.
@MainActor
final class HomeMistInput: ObservableObject {
    final class PortraitMotion: ObservableObject {
        @Published fileprivate(set) var tilt = CGSize.zero
    }

    let portrait = PortraitMotion()
    @Published private(set) var isPaging = false
    var pageProgress: CGFloat = 1 {
        didSet {
            let moving = pageProgress > 0.001 && pageProgress < 0.999
            if moving != isPaging { isPaging = moving }
        }
    }
    private var flow = Flow()
    nonisolated static let bleed: CGFloat = 56

    /// A damped follower in page widths. The closed form keeps the same timing
    /// across the idle, playback and gesture frame rates, including reversals.
    struct Flow {
        private var lastTime: TimeInterval?
        private(set) var position: CGFloat = 0
        private(set) var velocity: CGFloat = 0

        mutating func update(target: CGFloat, time: TimeInterval) {
            defer { self.lastTime = time }
            guard let lastTime, time >= lastTime, time - lastTime < 0.4 else {
                position = target
                velocity = 0
                return
            }
            let dt = CGFloat(time - lastTime)
            let decay: CGFloat = 10
            let frequency: CGFloat = 11
            let offset = position - target
            let sine = sin(frequency * dt) / frequency
            let cosine = cos(frequency * dt)
            let envelope = exp(-decay * dt)
            position = target + envelope * (offset * cosine + (velocity + decay * offset) * sine)
            let stiffness = decay * decay + frequency * frequency
            velocity = envelope * (velocity * cosine - (stiffness * offset + decay * velocity) * sine)
        }
    }

    struct Frame {
        var tilt: CGSize = .zero
        var point: CGPoint?
        var strength: Double = 0
        var pageProgress: CGFloat = 1
        var flow = Flow()

        var pageSweep: CGFloat { 4 * pageProgress * (1 - pageProgress) }
        var travel: CGFloat { 1 - pageProgress }
        var current: CGFloat {
            min(1, max(-1, (travel - flow.position) * 1.6 + flow.velocity * 0.26))
        }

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
            flow = Flow()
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
        flow.update(target: 1 - pageProgress, time: date.timeIntervalSinceReferenceDate)
        var result = Frame(tilt: portrait.tilt, pageProgress: pageProgress, flow: flow)
        if let touch {
            result.strength = Frame.touchStrength(after: date.timeIntervalSince(touch.time))
            if result.strength > 0 { result.point = touch.point }
            else { self.touch = nil }
        }
        return result
    }
}
