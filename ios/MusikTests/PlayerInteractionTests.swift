import Foundation
import XCTest
@testable import Musik

final class PlayerInteractionTests: XCTestCase {
    func testLyricsTimingHandlesLeadInDuplicateTimesAndBackwardSeek() {
        let lines = [(time: 1.0, text: "A"), (time: 2.0, text: "B"), (time: 2.0, text: "C")]
        XCTAssertNil(LyricsTiming.activeIndex(in: [], position: 0))
        XCTAssertNil(LyricsTiming.activeIndex(in: lines, position: 0.6))
        XCTAssertEqual(LyricsTiming.activeIndex(in: lines, position: 1.71), 2)
        XCTAssertEqual(LyricsTiming.activeIndex(in: lines, position: 30), 2)
        XCTAssertEqual(LyricsTiming.activeIndex(in: lines, position: 1), 0)
        XCTAssertNil(LyricsTiming.activeIndex(in: lines, position: .nan))
    }

    func testArtistRefreshSkipsIdenticalCatalogAndHandlesRemoval() async {
        let tracks = [Track(id: 1, album: "A"), Track(id: 2, album: "A")]
        let same = await ArtistDetailView.changedAlbums(for: "Artist", tracks: tracks, previous: tracks)
        XCTAssertNil(same)
        let added = await ArtistDetailView.changedAlbums(for: "Artist", tracks: tracks, previous: [])
        XCTAssertEqual(added?.first?.tracks, 2)
        XCTAssertEqual(added?.first?.coverTrackId, 1)
        let removed = await ArtistDetailView.changedAlbums(for: "Artist", tracks: [], previous: tracks)
        XCTAssertEqual(removed, [])
    }

    func testArtistRefreshWaitsForReturnAndFiresOnce() {
        var pull = ArtistPullRefresh()
        for offset: CGFloat in [0, 30, 95, 220, 85, 100, 50, 5] {
            XCTAssertFalse(pull.update(.init(offset)))
        }
        XCTAssertTrue(pull.update(.init(0)))
        XCTAssertFalse(pull.update(.init(-5)))
        XCTAssertFalse(pull.update(.init(90)))
        XCTAssertTrue(pull.update(.init(0.5)))
    }

    func testArtistShortPullAndScrollingDoNotRefresh() {
        var pull = ArtistPullRefresh()
        for offset: CGFloat in [-200, 0, 35, 89, 15, 0] {
            XCTAssertFalse(pull.update(.init(offset)))
        }
    }

    func testCoverPullOnlyStartsDownwardAtTop() {
        let down = CGPoint(x: 10, y: 120)
        XCTAssertTrue(CoverDismiss.begins(down, atTop: true))
        XCTAssertFalse(CoverDismiss.begins(down, atTop: false))
        XCTAssertFalse(CoverDismiss.begins(CGPoint(x: 0, y: -120), atTop: true))
        XCTAssertFalse(CoverDismiss.begins(CGPoint(x: 110, y: 100), atTop: true))
    }

    func testCoverPullAcceptsTravelOrFlickAndCancelsOnReversal() {
        XCTAssertTrue(CoverDismiss.commits(distance: 70, velocity: 0))
        XCTAssertTrue(CoverDismiss.commits(distance: 24, velocity: 640))
        XCTAssertFalse(CoverDismiss.commits(distance: 8, velocity: 900))
        XCTAssertFalse(CoverDismiss.commits(distance: 40, velocity: 0))
        XCTAssertFalse(CoverDismiss.commits(distance: 70, velocity: -400))
    }

    func testHorizontalIntentRejectsVerticalAndDiagonalMotion() {
        XCTAssertFalse(CoverSwipeDirection.horizontal(.zero))
        XCTAssertFalse(CoverSwipeDirection.horizontal(CGPoint(x: 0, y: 120)))
        XCTAssertFalse(CoverSwipeDirection.horizontal(CGPoint(x: 110, y: 100)))
        XCTAssertTrue(CoverSwipeDirection.horizontal(CGPoint(x: -160, y: 25)))
    }

    func testSwipeUsesTravelVelocityAndDirection() {
        XCTAssertNil(CoverSwipeDirection.resolve(delta: 0, velocity: 2500, threshold: 90))
        XCTAssertNil(CoverSwipeDirection.resolve(delta: -65, velocity: 550, threshold: 90))
        XCTAssertNil(CoverSwipeDirection.resolve(delta: 32, velocity: 0, threshold: 90))
        XCTAssertEqual(CoverSwipeDirection.resolve(delta: -55, velocity: -450, threshold: 90), .next)
        XCTAssertEqual(CoverSwipeDirection.resolve(delta: 92, velocity: 0, threshold: 90), .previous)
        XCTAssertGreaterThan(CoverSwipeDirection.next.entryOffset, 0)
        XCTAssertLessThan(CoverSwipeDirection.previous.entryOffset, 0)
    }

    func testDismissConsumesDeferredRouteOnOriginalTabOnce() {
        var player = PlayerPresentation()
        XCTAssertTrue(player.begin(sourceTab: 2, originTab: 2))
        XCTAssertEqual(player.sourceTab, 2)
        XCTAssertNil(player.route(.artist("Artist"), from: 0))
        XCTAssertFalse(player.begin(sourceTab: 0, originTab: 0))
        let destination = player.didDismiss()
        XCTAssertEqual(destination?.tab, 2)
        XCTAssertEqual(destination?.route, .artist("Artist"))
        XCTAssertNil(player.didDismiss())
        XCTAssertTrue(player.begin(sourceTab: nil, originTab: 1))
        XCTAssertNil(player.sourceTab)
    }

    func testRouteWhenPlayerClosedIsImmediate() {
        var player = PlayerPresentation()
        XCTAssertEqual(player.route(.album(artist: nil, album: "Album"), from: 3)?.tab, 3)
        XCTAssertNil(player.didDismiss())
    }

    func testStaleLikeCannotAffectAnotherTrackOrReopenedView() {
        let like = PendingHeart(occurrence: 4, requested: true)
        XCTAssertTrue(like.matches(like, occurrence: 4))
        XCTAssertFalse(like.matches(like, occurrence: 5))
        XCTAssertFalse(like.matches(nil, occurrence: 4))
        XCTAssertFalse(like.matches(PendingHeart(occurrence: 4, requested: false), occurrence: 4))
    }

    func testSeekDraftClampsAndCannotCommitToAnotherOccurrence() {
        let draft = ScrubDraft(occurrence: 1, fraction: ScrubDraft.fraction(point: 75, width: 100))
        XCTAssertEqual(draft.target(occurrence: 1, duration: 240), 180)
        XCTAssertNil(draft.target(occurrence: 2, duration: 240))
        XCTAssertNil(draft.target(occurrence: 1, duration: 0))
        XCTAssertEqual(ScrubDraft.fraction(point: -15, width: 100), 0)
        XCTAssertEqual(ScrubDraft.fraction(point: 110, width: 100), 1)
    }

    func testSameLyricsLineCanCenterAfterManualScroll() {
        var follow = LyricsFollowing<Int>()
        XCTAssertFalse(follow.claim(10, needsCentering: false))
        follow.suspend()
        XCTAssertFalse(follow.claim(10, needsCentering: true))
        XCTAssertNil(follow.followed)
        follow.resume()
        XCTAssertTrue(follow.claim(10, needsCentering: true))
        XCTAssertFalse(follow.claim(10, needsCentering: true))
        XCTAssertTrue(follow.claim(1, needsCentering: true))
    }

    func testProgressExtrapolatesOnlyUntilNextExpectedSample() {
        XCTAssertEqual(PlaybackClock.displayPosition(position: 40, duration: 90, elapsed: 0.25, interpolate: true), 40.25)
        XCTAssertEqual(PlaybackClock.displayPosition(position: 40, duration: 90, elapsed: 2, interpolate: true), 40.5)
        XCTAssertEqual(PlaybackClock.displayPosition(position: 89.9, duration: 90, elapsed: 2, interpolate: true), 90)
        XCTAssertEqual(PlaybackClock.displayPosition(position: 40, duration: 90, elapsed: 2, interpolate: false), 40)
    }

    func testHiddenInactiveAndPausedAnimationWorkStops() {
        XCTAssertTrue(PlayerMotionActivity.canTick(visible: true, foreground: true, paused: false))
        XCTAssertFalse(PlayerMotionActivity.canTick(visible: false, foreground: true, paused: false))
        XCTAssertFalse(PlayerMotionActivity.canTick(visible: true, foreground: false, paused: false))
        XCTAssertFalse(PlayerMotionActivity.canTick(visible: true, foreground: true, paused: true))
    }
}
