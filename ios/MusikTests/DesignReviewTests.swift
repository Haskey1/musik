import SwiftUI
import XCTest
@testable import Musik

final class DesignReviewTests: XCTestCase {
    private func image(_ primary: UIColor, _ accent: UIColor) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: 24, height: 24), format: format).image { context in
            primary.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 24, height: 24))
            accent.setFill()
            context.fill(CGRect(x: 16, y: 0, width: 8, height: 24))
        }
    }

    private func components(_ color: UIColor) -> (hue: CGFloat, saturation: CGFloat) {
        var h: CGFloat = 0, s: CGFloat = 0
        XCTAssertTrue(color.getHue(&h, saturation: &s, brightness: nil, alpha: nil))
        return (h, s)
    }

    func testTwoCoverHuesAndNeutralFallback() throws {
        let red = try XCTUnwrap(CoverColor.palette(in: image(.red, .blue)))
        let blue = try XCTUnwrap(CoverColor.palette(in: image(.blue, .red)))
        XCTAssertEqual(components(red.primary).hue, 0, accuracy: 0.02)
        XCTAssertEqual(components(red.secondary).hue, 2 / 3, accuracy: 0.02)
        XCTAssertEqual(components(blue.primary).hue, components(red.secondary).hue, accuracy: 0.02)
        for color in [UIColor.white, .black, .gray] {
            let grey = try XCTUnwrap(CoverColor.palette(in: image(color, .white)))
            XCTAssertEqual(components(grey.primary).saturation, 0, accuracy: 0.01)
            XCTAssertEqual(grey.primary, grey.secondary)
        }
        let single = try XCTUnwrap(CoverColor.palette(in: image(.green, .green)))
        XCTAssertEqual(single.primary, single.secondary)
        XCTAssertNil(CoverColor.palette(in: UIImage()))
    }

    @MainActor
    func testRenderedLightBackdropFollowsArtwork() async throws {
        func sample(_ color: UIColor, id: Int) async throws -> [Int] {
            let key = ArtworkView.LoadKey(trackId: id, size: 96, server: "", photo: nil, alternate: nil)
            let preview = await PlayerCoverPreview.prepare(key: key, image: image(color, color))
            let view = CoverBackdrop(trackId: id, preview: preview)
                .frame(width: 320, height: 640)
                .environment(\.colorScheme, .light)
            let renderer = ImageRenderer(content: view)
            let output = try XCTUnwrap(renderer.cgImage)
            let area = try XCTUnwrap(output.cropping(to: CGRect(x: 8, y: 180, width: 16, height: 16)))
            var pixel = [UInt8](repeating: 0, count: 4)
            let context = try XCTUnwrap(CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8,
                                                  bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.draw(area, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            return pixel.map(Int.init)
        }
        let red = try await sample(.red, id: 1)
        let blue = try await sample(.blue, id: 2)
        let gray = try await sample(.gray, id: 3)
        XCTAssertGreaterThan(red[0] - red[2], 35)
        XCTAssertGreaterThan(blue[2] - blue[0], 35)
        XCTAssertLessThan(abs(gray[0] - gray[2]), 10)
    }

    func testMoodContrastIncludesDecorativeStripe() {
        func luminance(_ rgb: UInt32, white: Double = 0) -> Double {
            func channel(_ shift: Int) -> Double {
                let x = Double((rgb >> shift) & 255) / 255 * (1 - white) + white
                return x <= 0.04045 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * channel(16) + 0.7152 * channel(8) + 0.0722 * channel(0)
        }
        for dark in [true, false] {
            for mood in MoodSwatch.allCases {
                let palette = mood.colors(dark: dark)
                for background in [palette.start, palette.end] {
                    for stripe in [0.0, 0.07] {
                        let a = luminance(background, white: stripe)
                        let b = luminance(palette.ink)
                        XCTAssertGreaterThanOrEqual((max(a, b) + 0.05) / (min(a, b) + 0.05), 4.5)
                    }
                }
            }
        }
    }

    @MainActor
    func testMissingMetadataIsNotZero() {
        XCTAssertNil(ProfileView.displayConfidence(nil))
        XCTAssertNil(ProfileView.displayConfidence(.nan))
        XCTAssertEqual(ProfileView.displayConfidence(0), 0)
        XCTAssertEqual(ProfileView.displayConfidence(0.52), 0.52)
        XCTAssertEqual(ProfileView.displayConfidence(2), 1)
        XCTAssertEqual(TrackRow.durationLabel(nil), "—")
        XCTAssertEqual(TrackRow.durationLabel(0), "—")
        XCTAssertEqual(TrackRow.durationLabel(207), "3:27")
        XCTAssertEqual(formatTime(0), "0:00")
        XCTAssertFalse(DownloadsView.emptyHint(autoSave: false).contains("автоматически"))
        XCTAssertTrue(DownloadsView.emptyHint(autoSave: true).contains("автоматически"))
    }

    @MainActor
    func testHomeLayoutProtectsLargeTypeAndPortrait() {
        XCTAssertEqual(HomeLayout.heroHeight(390, banner: true, mini: true, size: .large), 350)
        XCTAssertEqual(HomeLayout.heroHeight(390, banner: false, mini: true, size: .large), 390)
        XCTAssertEqual(HomeLayout.heroHeight(390, banner: true, mini: false, size: .large), 390)
        XCTAssertEqual(HomeLayout.heroHeight(480, banner: true, mini: true, size: .xxLarge), 480)
        XCTAssertEqual(RadioArtistBackdrop.fadeStart(textEdge: 221, width: 430) * 430, 229, accuracy: 0.1)
        XCTAssertEqual(RadioArtistBackdrop.fadeStart(textEdge: 0, width: 430), 0.32)
        XCTAssertLessThan(RadioArtistBackdrop.fadeStart(textEdge: 600, width: 320), 1)
    }
}
