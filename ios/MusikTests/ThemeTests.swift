import SwiftUI
import UIKit
import XCTest
@testable import Musik

final class ThemeTests: XCTestCase {
    func testPaletteFollowsSystemAppearance() {
        let background = UIColor(Theme.background)
        let text = UIColor(Theme.cream)
        let light = UITraitCollection(userInterfaceStyle: .light)
        let dark = UITraitCollection(userInterfaceStyle: .dark)
        XCTAssertGreaterThan(luminance(background, light), luminance(text, light))
        XCTAssertLessThan(luminance(background, dark), luminance(text, dark))
    }

    func testTextContrastOnSolidSurfaces() {
        for style in [UIUserInterfaceStyle.light, .dark] {
            let traits = UITraitCollection(userInterfaceStyle: style)
            for surface in [Theme.background, Theme.surface, Theme.surfaceHigh, CollectionStyle.surface] {
                for label in [Theme.cream, Theme.muted, Theme.accentBright] {
                    let a = luminance(UIColor(surface), traits)
                    let b = luminance(UIColor(label), traits)
                    XCTAssertGreaterThanOrEqual((max(a, b) + 0.05) / (min(a, b) + 0.05), 4.5,
                                                "\(label) on \(surface) in \(style)")
                }
            }
        }
    }

    private func luminance(_ color: UIColor, _ traits: UITraitCollection) -> Double {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0
        XCTAssertTrue(color.resolvedColor(with: traits).getRed(&r, green: &g, blue: &b, alpha: nil))
        func linear(_ channel: CGFloat) -> Double {
            let c = Double(channel)
            return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b)
    }
}
