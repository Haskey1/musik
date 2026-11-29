import UIKit
import XCTest
@testable import Musik

final class PlayerAndRadioTests: XCTestCase {
    func testMiniPlayerAllowsItsOpenTapWhileCoverDoesNot() async throws {
        try await MainActor.run {
            let surface = PlayerPanSurface.Surface(frame: .zero)
            let tap = try XCTUnwrap(surface.gestureRecognizers?.compactMap { $0 as? UITapGestureRecognizer }.first)
            let pan = try XCTUnwrap(surface.gestureRecognizers?.compactMap { $0 as? UIPanGestureRecognizer }.first)

            XCTAssertFalse(tap.isEnabled)
            XCTAssertFalse(surface.gestureRecognizerShouldBegin(tap))
            surface.onTap = {}
            XCTAssertTrue(tap.isEnabled)
            XCTAssertTrue(surface.gestureRecognizerShouldBegin(tap))
            XCTAssertFalse(surface.gestureRecognizerShouldBegin(pan))
            surface.onTap = nil
            XCTAssertFalse(tap.isEnabled)
        }
    }

    func testRadioPaletteTransitionTakesShortestPathAcrossRed() {
        let start = Date(timeIntervalSinceReferenceDate: 10)
        let previous = MistPalette(tint: UIColor(hue: 0.95, saturation: 0.8, brightness: 0.7, alpha: 1))
        let target = MistPalette(tint: UIColor(hue: 0.05, saturation: 0.8, brightness: 0.7, alpha: 1))
        let transition = MistPaletteTransition(previous: previous, target: target, startedAt: start)

        XCTAssertEqual(transition.palette(at: start).primary, previous.primary, accuracy: 0.0001)
        let middleHue = transition.palette(at: start.addingTimeInterval(0.425)).primary
        XCTAssertLessThan(min(middleHue, 1 - middleHue), 0.0001)
        XCTAssertEqual(transition.palette(at: start.addingTimeInterval(1)).primary, target.primary, accuracy: 0.0001)
    }

    func testMistRetargetsFromVisiblePaletteWhenSkippingSlides() {
        let start = Date(timeIntervalSinceReferenceDate: 10)
        let first = MistPalette(primary: 0.08, secondary: 0.96)
        let next = MistPalette(primary: 0.49, secondary: 0.60)
        let last = MistPalette(primary: 0.72, secondary: 0.88)
        let transition = MistPaletteTransition(previous: first, target: next, startedAt: start)

        let mid = start.addingTimeInterval(0.4)
        let visible = transition.palette(at: mid)
        let interrupted = transition.moving(to: last, at: mid)

        XCTAssertEqual(interrupted.palette(at: mid).primary, visible.primary, accuracy: 0.0001)
        XCTAssertEqual(interrupted.palette(at: mid).secondary, visible.secondary, accuracy: 0.0001)
        XCTAssertEqual(interrupted.palette(at: mid.addingTimeInterval(1)).primary, last.primary, accuracy: 0.0001)
    }

    func testRadioLightAccentsBuildAndDecayOverSeveralFrames() {
        let quiet = PlaybackAudioLevels()
        let loud = PlaybackAudioLevels(level: 1, bass: 1)
        let firstFrame = quiet.easing(toward: loud, elapsed: 1.0 / 30)
        let accent = quiet.easing(toward: loud, elapsed: 0.16)
        let firstFrameAfter = accent.easing(toward: quiet, elapsed: 1.0 / 30)
        let settled = accent.easing(toward: quiet, elapsed: 1.5)

        XCTAssertLessThan(firstFrame.bass, 0.4)
        XCTAssertGreaterThan(firstFrame.bass, firstFrame.level)
        XCTAssertGreaterThan(accent.bass, 0.8)
        XCTAssertGreaterThan(firstFrameAfter.bass, accent.bass * 0.8)
        XCTAssertLessThan(settled.bass, 0.02)
        XCTAssertLessThan(settled.level, 0.02)
    }
}
