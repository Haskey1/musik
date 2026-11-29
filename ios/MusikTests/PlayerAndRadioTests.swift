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
        let previous = RadioPalette(tint: UIColor(hue: 0.95, saturation: 0.8, brightness: 0.7, alpha: 1))
        let target = RadioPalette(tint: UIColor(hue: 0.05, saturation: 0.8, brightness: 0.7, alpha: 1))
        let transition = RadioPaletteTransition(previous: previous, target: target, startedAt: start)

        XCTAssertEqual(transition.palette(at: start).primary, previous.primary, accuracy: 0.0001)
        let middleHue = transition.palette(at: start.addingTimeInterval(0.425)).primary
        XCTAssertLessThan(min(middleHue, 1 - middleHue), 0.0001)
        XCTAssertEqual(transition.palette(at: start.addingTimeInterval(1)).primary, target.primary, accuracy: 0.0001)
    }
}
