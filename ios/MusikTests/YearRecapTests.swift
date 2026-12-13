import CoreGraphics
import XCTest
@testable import Musik

final class YearRecapTests: XCTestCase {
    func testMonthAudioPrioritizesVisibleTrackAndSilencesStaleLoops() {
        let ids = [11, 22, 33, 44]
        let normal = RecapAudioPlan(playlist: ids, monthTrack: nil, ending: false)
        let first = RecapAudioPlan(playlist: ids, monthTrack: 11, ending: false)
        let next = RecapAudioPlan(playlist: ids, monthTrack: 22, ending: false)
        XCTAssertNotEqual(normal, first)
        XCTAssertEqual(next.ids, [22, 11, 33, 44])
        XCTAssertTrue(next.waitingForMonth(current: 11, ready: nil))
        XCTAssertTrue(next.waitingForMonth(current: 11, ready: 33))
        XCTAssertFalse(next.waitingForMonth(current: 11, ready: 22))
        XCTAssertFalse(next.waitingForMonth(current: 22, ready: nil))
        XCTAssertFalse(normal.waitingForMonth(current: 11, ready: nil))
        XCTAssertTrue(first.waitingForMonth(current: 22, ready: nil))
    }

    func testCalendarPreservesWeekdayGapsAndHighlightsOnlyTheStreak() {
        let dates = ["2026-01-01", "2026-01-03", "2026-01-04", "2026-01-06"]
        XCTAssertEqual(RecapCalendar.cells(dates: dates, streak: 2, endDate: dates[2]),
                       [-1, -1, -1, 1, 0, 2, 2, 0, 1])
        XCTAssertTrue(RecapCalendar.cells(dates: [], streak: 0, endDate: "").isEmpty)
    }

    func testCoverHandoffReachesTheFirstRowAndRestoresItsOpacity() throws {
        let start = Date(timeIntervalSinceReferenceDate: 42)
        let hero = CGRect(x: 54, y: 170, width: 280, height: 280)
        let row = CGRect(x: 61, y: 276, width: 44, height: 44)
        let departure = RecapCoverDeparture(from: hero, page: .tracks, requestedAt: start)
        let flight = try XCTUnwrap(departure.flight(to: row, at: start))
        let middle = flight.rect(at: start.addingTimeInterval(RecapCoverFlight.duration / 2))
        let after = start.addingTimeInterval(1)

        XCTAssertEqual(flight.rect(at: start), hero)
        XCTAssertEqual(middle.width, (hero.width + row.width) / 2, accuracy: 0.001)
        let early = flight.rect(at: start.addingTimeInterval(RecapCoverFlight.duration * 0.1))
        XCTAssertLessThan(hero.width - early.width, (hero.width - row.width) * 0.05)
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

    func testNewStoryDecodesAndKeepsOneSoundtrackAcrossHabitCards() throws {
        let data = Data("""
        {"year":2026,"stats":{"listened_seconds":1234,"plays":32,"finish_rate":0.8,
          "tracks":[{"track_id":2,"title":"Title","artist":"Artist","count":3}],"artists":[]},
          "story":{"first":{"track_id":2,"title":"Title","artist":"Artist","count":3},
          "first_at":"2026-10-19 19:45","plays":30,"tracks":22,"artists":18,"singles":17,
          "days":["2026-10-19","2026-10-20","2026-10-21"],"streak":3,"streak_end":"2026-10-21",
          "hours":[0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,10,20,0,0,0,0],
          "best_day":"2026-10-20","day_seconds":600,"day_plays":12,"tempo":120,
          "skips":0,"visits":0,"discoveries":0,"album":"","album_artist":"","album_plays":0,"album_tracks":0}}
        """.utf8)
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let recap = try decoder.decode(RecapPayload.self, from: data)
        XCTAssertEqual(recap.pages, [.intro, .welcome, .first, .time, .world, .streak, .clock, .day, .pulse,
                                      .character, .track, .finish, .goodbye])
        XCTAssertEqual(recap.story?.character?.name, "Исследователь")
        XCTAssertEqual(recap.story?.peak, 19)
        XCTAssertEqual(recap.story?.daypart.percentage, 100)
        XCTAssertEqual(recap.soundtrack(for: .time)?.trackId, 2)
        XCTAssertEqual(recap.soundtrack(for: .clock)?.trackId, 2)
        XCTAssertNil(recap.soundtrack(for: .goodbye))
    }

    @MainActor
    func testEqualPowerBlend() {
        for step in 0...100 {
            let pair = RecapSoundtrack.levels(Double(step) / 100)
            XCTAssertEqual(pair.incoming * pair.incoming + pair.outgoing * pair.outgoing, 1, accuracy: 0.0001)
        }
        XCTAssertEqual(RecapSoundtrack.levels(0).incoming, 0)
        XCTAssertEqual(RecapSoundtrack.levels(1).outgoing, 0, accuracy: 0.0001)
    }

    func testHoldFreezesTimelineWithoutAdvancingOnResume() {
        let start = Date(timeIntervalSinceReferenceDate: 100)
        var clock = RecapClock(now: start)
        clock.pause(true, at: start.addingTimeInterval(2))
        XCTAssertEqual(clock.elapsed(start.addingTimeInterval(9)), 2)
        clock.pause(false, at: start.addingTimeInterval(10))
        XCTAssertEqual(clock.elapsed(start.addingTimeInterval(11)), 3)
    }

    @MainActor
    func testMosaicSpreadsAcrossTheCardOverSeveralSeconds() {
        XCTAssertEqual(RecapMosaic.arrival(x: 0, y: 0, radius: 5, time: 1), 1)
        XCTAssertEqual(RecapMosaic.arrival(x: 3, y: 4, radius: 5, time: 5), 0)
        XCTAssertEqual(RecapMosaic.arrival(x: 3, y: 4, radius: 5, time: 9), 1)
    }

    @MainActor
    func testNextSongStaysBehindTheLeadDuringFirstQuarter() {
        let blend = RecapSoundtrack.levels(0.25)
        XCTAssertLessThan(blend.incoming, 0.34)
        XCTAssertGreaterThan(blend.outgoing, 0.93)
        XCTAssertEqual(RecapSoundtrack.levels(0.75).outgoing, blend.incoming, accuracy: 0.001)
    }
}
