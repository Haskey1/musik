import XCTest
@testable import Musik

final class MorningTests: XCTestCase {
    func testRefreshDoesNotMarkStartedTracksNewAgain() {
        let fresh = Track(id: 5, plays: 0)
        XCTAssertTrue(MorningEdition.unheard(fresh, starts: []))
        XCTAssertFalse(MorningEdition.unheard(fresh, starts: [5, 6]))
        XCTAssertFalse(MorningEdition.unheard(Track(id: 7, plays: 1), starts: []))
    }

    func testMoscowDayAndThirtyDatesAcrossNewYear() throws {
        let instant = try XCTUnwrap(ISO8601DateFormatter().date(from: "2025-12-31T21:00:00Z"))
        let days = MorningEdition.days(through: instant)
        XCTAssertEqual(days.count, 30)
        XCTAssertEqual(MorningEdition.format(days[0]), "2025-12-03")
        XCTAssertEqual(MorningEdition.format(days[29]), "2026-01-01")
    }

    func testMorningTrackDecodingAndDuration() throws {
        let json = #"{"date":"2026-01-01","tracks":[{"id":7,"duration":3600,"plays":0},{"id":1,"duration":360}]}"#
        let issue = try JSONDecoder().decode(MorningEdition.self, from: Data(json.utf8))
        XCTAssertEqual(issue.summary, "2 новых трека · 1 ч 06 мин")
        XCTAssertEqual(issue.tracks.map(\.id), [7, 1])
        XCTAssertEqual(issue.tracks.first?.plays, 0)
        XCTAssertNil(issue.tracks.last?.plays)
        XCTAssertEqual(MorningEdition(date: issue.date, tracks: []).summary, "Пока нет новых треков")
    }
}
