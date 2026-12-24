import SwiftUI
import XCTest
@testable import Musik

final class InterfaceTests: XCTestCase {
    func testRussianCounts() {
        let cases = [(0, 2), (1, 0), (2, 1), (4, 1), (5, 2), (10, 2), (11, 2), (12, 2),
                     (14, 2), (20, 2), (21, 0), (22, 1), (25, 2), (101, 0), (111, 2), (121, 0)]
        let nouns: [((Int) -> String, [String])] = [
            (RussianCount.tracks, ["трек", "трека", "треков"]),
            (RussianCount.versions, ["версия", "версии", "версий"]),
            (RussianCount.plays, ["прослушивание", "прослушивания", "прослушиваний"]),
            (RussianCount.artists, ["артист", "артиста", "артистов"]),
            (RussianCount.albums, ["альбом", "альбома", "альбомов"]),
            (RussianCount.days, ["день", "дня", "дней"]),
            (RussianCount.hours, ["час", "часа", "часов"]),
            (RussianCount.minutes, ["минута", "минуты", "минут"])
        ]
        for (n, index) in cases {
            for (form, expected) in nouns {
                XCTAssertEqual(form(n), expected[index], "\(n) → \(expected[index])")
            }
        }
        XCTAssertEqual(tracksWord(111), "треков")
        XCTAssertEqual(RussianCount.tracks(-21), "трек")
    }

    @MainActor
    func testSmallButtonLabelGetsMinimumLayoutSize() {
        let host = UIHostingController(rootView:
            Button {} label: { Color.clear.frame(width: 26, height: 24).tapTarget() }
                .buttonStyle(.plain)
        )
        let size = host.sizeThatFits(in: CGSize(width: 200, height: 200))
        XCTAssertEqual(size.width, 44, accuracy: 0.01)
        XCTAssertEqual(size.height, 44, accuracy: 0.01)
    }
}
