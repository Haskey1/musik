import XCTest
@testable import Musik

final class CollectionStyleTests: XCTestCase {
    func testTimeLabels() {
        XCTAssertEqual(CollectionStyle.duration(0), "0 мин")
        XCTAssertEqual(CollectionStyle.duration(59), "Меньше минуты")
        XCTAssertEqual(CollectionStyle.duration(60), "1 мин")
        XCTAssertEqual(CollectionStyle.duration(3600), "1 ч 0 мин")
        XCTAssertEqual(CollectionStyle.duration(27 * 3600 + 90), "27 ч 1 мин")
    }

    func testSavedSummaryHandlesIncompleteMetadata() {
        let bytes = Int64(2048)
        let size = formatBytes(bytes)
        func summary(_ durations: [Double?]) -> String {
            let items = durations.enumerated().map { index, duration in
                SavedTrack(id: index, duration: duration, file: "fixture.m4a",
                           bytes: 0, savedAt: Date(timeIntervalSince1970: 0), auto: false)
            }
            return CollectionStyle.savedSummary(items, bytes: bytes)
        }
        XCTAssertEqual(summary([]), size)
        XCTAssertEqual(summary([nil, 0, -1, .nan]), size)
        XCTAssertEqual(summary([40, nil]), size)
        XCTAssertEqual(summary([1800, 1830, 30]), "1 ч 1 мин · \(size)")
        XCTAssertEqual(summary([1800, nil, 60]), "Минимум 31 мин · \(size)")
    }
}
