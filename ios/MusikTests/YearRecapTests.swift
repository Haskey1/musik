import XCTest
@testable import Musik

final class YearRecapTests: XCTestCase {
    func testRecapSkipsStoriesWithoutHistoryOrUsableMetadata() {
        let empty = RecapPayload(
            year: 2026, stats: ListeningPeriod(listenedSeconds: 0, plays: 0, finishRate: 0, tracks: [], artists: []),
            artistTrack: nil
        )
        XCTAssertEqual(empty.pages, [.intro, .finish])

        let incomplete = RecapPayload(
            year: 2026,
            stats: ListeningPeriod(listenedSeconds: 42, plays: 1, finishRate: 0,
                                   tracks: [ListeningTrack(trackId: 1, title: " ", artist: "Artist", count: 1)],
                                   artists: [ArtistCount(artist: "Artist", count: 1)]),
            artistTrack: nil
        )
        XCTAssertEqual(incomplete.pages, [.intro, .time, .finish])
        XCTAssertNil(incomplete.soundtrack(for: .time))
    }

    func testRecapUsesListeningTotalsAndTheTracksFeaturedInEachStory() {
        let leader = ListeningTrack(trackId: 1, title: "Most played", artist: "Artist", count: 4)
        let second = ListeningTrack(trackId: 2, title: "On repeat", artist: "Other", count: 3)
        let recap = RecapPayload(
            year: 2026,
            stats: ListeningPeriod(listenedSeconds: 180, plays: 8, finishRate: 0,
                                   tracks: [leader, second],
                                   artists: [ArtistCount(artist: "Artist", count: 5), ArtistCount(artist: "Other", count: 3)]),
            artistTrack: leader
        )

        XCTAssertEqual(recap.pages, [.intro, .time, .track, .tracks, .artist, .artists, .repeatTrack, .finish])
        XCTAssertEqual(recap.repeatTrack?.trackId, second.trackId)
        XCTAssertEqual(recap.soundtrack(for: .track)?.trackId, leader.trackId)
        XCTAssertEqual(recap.soundtrack(for: .tracks)?.trackId, second.trackId)
        XCTAssertEqual(recap.soundtrack(for: .artist)?.trackId, leader.trackId)
        XCTAssertEqual(recap.soundtrack(for: .repeatTrack)?.trackId, second.trackId)
        XCTAssertNil(recap.soundtrack(for: .finish))
    }

    func testIncompleteLeaderIsNotReplacedByRunnerUp() {
        let recap = RecapPayload(
            year: 2026,
            stats: ListeningPeriod(listenedSeconds: 0, plays: 7, finishRate: 0,
                                   tracks: [ListeningTrack(trackId: 1, title: "", artist: "Artist", count: 5),
                                            ListeningTrack(trackId: 2, title: "Runner up", artist: "Artist", count: 2)],
                                   artists: [ArtistCount(artist: "Artist", count: 7)]),
            artistTrack: nil
        )

        XCTAssertNil(recap.trackOfYear)
        XCTAssertNil(recap.repeatTrack)
        XCTAssertEqual(recap.pages, [.intro, .finish])
        XCTAssertEqual(recap.chart.map(\.trackId), [2])
    }
}
