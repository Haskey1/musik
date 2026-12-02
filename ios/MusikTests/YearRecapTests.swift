import CoreGraphics
import XCTest
@testable import Musik

final class YearRecapTests: XCTestCase {
    func testCoverHandoffReachesTheFirstRowAndRestoresItsOpacity() throws {
        let start = Date(timeIntervalSinceReferenceDate: 42)
        let hero = CGRect(x: 54, y: 170, width: 280, height: 280)
        let row = CGRect(x: 61, y: 276, width: 44, height: 44)
        let departure = RecapCoverDeparture(from: hero, page: .tracks, requestedAt: start)
        let flight = try XCTUnwrap(departure.flight(to: row, at: start))
        let middle = flight.rect(at: start.addingTimeInterval(RecapCoverFlight.duration / 2))
        let after = start.addingTimeInterval(1)

        XCTAssertEqual(flight.rect(at: start), hero)
        XCTAssertGreaterThan(middle.width, row.width)
        XCTAssertLessThan(middle.width, hero.width)
        XCTAssertGreaterThan(flight.inlineOpacity(at: start), 0)
        XCTAssertEqual(flight.rect(at: after), row)
        XCTAssertEqual(flight.inlineOpacity(at: after), 1)
        XCTAssertNil(departure.flight(to: row, at: after))
    }

    func testCoverFlightUsesOnlyMeasuredDestinationsInTheViewport() {
        let hero = CGRect(x: 54, y: 170, width: 280, height: 280)
        let viewport = CGRect(x: 20, y: 100, width: 350, height: 620)
        var layout = RecapCoverLayout(viewport: viewport, frames: [.track: hero])

        XCTAssertEqual(layout.visibleFrame(for: .track), hero)
        XCTAssertNil(layout.visibleFrame(for: .tracks))
        layout.frames[.tracks] = CGRect(x: 60, y: 730, width: 44, height: 44)
        XCTAssertNil(layout.visibleFrame(for: .tracks))
    }

    func testCoverDisplacesNearbyMistAndLeavesDistantMistAlone() {
        let cover = MusicMist.Cover(rect: CGRect(x: 70, y: 140, width: 200, height: 200),
                                    displacement: CGVector(dx: 4, dy: 0), halo: 1)
        let nearby = CGPoint(x: 234, y: 240)
        let distant = CGPoint(x: 700, y: 240)

        XCTAssertGreaterThan(cover.push(nearby, phase: 0).x, nearby.x)
        XCTAssertEqual(cover.push(distant, phase: 0), distant)
    }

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
