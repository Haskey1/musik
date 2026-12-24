import AVFoundation
import XCTest
@testable import Musik

final class OfflineRecoveryTests: XCTestCase {
    func testRadioOutageShuffleRepeatAndRecoveryAtBoundary() {
        let tracks = PlayerController.offlineQueue(upcoming: [Track(id: 20), Track(id: 30)],
                                                   saved: [Track(id: 20), Track(id: 40)],
                                                   excluding: 10) { _ in true }
        var queue = LocalPlaybackQueue(tracks: tracks, automatic: true,
                                       interruptedSession: "radio", heard: [10])
        XCTAssertEqual(queue.select(0).id, 20)
        XCTAssertEqual(end(queue, online: false), .restartLocal)
        XCTAssertTrue(queue.shuffle { $0 != 20 })
        XCTAssertEqual(Set(queue.tracks.map(\.id)), [30, 40])
        let local = queue.select(0)
        XCTAssertEqual(queue.interruptedSession, "radio")
        XCTAssertEqual(queue.heard, [10, 20, local.id])
        XCTAssertEqual(end(queue, online: true), .restartLocal) // path only
        queue.reachable = true
        XCTAssertEqual(end(queue, online: false), .restartLocal)
        XCTAssertEqual(end(queue, online: true), .advance)
        XCTAssertTrue(queue.canReturn(online: true))
        let response = PlayPayload(current: Track(id: 10), queue: [
            QueueItem(trackId: 20), QueueItem(trackId: local.id), QueueItem(trackId: 50)
        ])
        XCTAssertEqual(response.recoveryTrackID(avoiding: queue.heard), 50)
        queue.reachable = false
        XCTAssertEqual(end(queue, online: true), .restartLocal)
    }

    func testManualOfflineNeverReturnsToRadioOrWraps() {
        var queue = LocalPlaybackQueue(tracks: [Track(id: 1), Track(id: 2)])
        XCTAssertTrue(queue.shuffle { _ in true })
        queue.reachable = true
        _ = queue.select(1)
        XCTAssertFalse(queue.canReturn(online: true))
        XCTAssertEqual(end(queue, online: true), .restartLocal)
        XCTAssertNil(queue.nextIndex { _ in true })
        XCTAssertTrue(queue.heard.isEmpty)
    }

    func testShuffleAfterProbeKeepsReachabilityAndEmptyShuffleDoesNotDestroyQueue() {
        var queue = LocalPlaybackQueue(tracks: [Track(id: 5)], automatic: true, reachable: true)
        XCTAssertTrue(queue.shuffle { _ in true })
        XCTAssertFalse(queue.shuffle { _ in false })
        XCTAssertEqual(queue.tracks.map(\.id), [5])
        XCTAssertTrue(queue.canReturn(online: true))
        XCTAssertNil(queue.nextIndex { _ in true })
    }

    func testEmptyCachePauseCancelsAutomaticResumeEvenDuringProbe() {
        var wait = NetworkWait.resume
        XCTAssertFalse(wait.shouldResume(ready: false, busy: false))
        XCTAssertFalse(wait.shouldResume(ready: true, busy: true))
        wait.pause()
        XCTAssertFalse(wait.shouldResume(ready: true, busy: false))
        wait = .resume
        XCTAssertTrue(wait.shouldResume(ready: true, busy: false))
        wait = .none
        wait.pause()
        XCTAssertEqual(wait, .none)
    }

    func testRemoteNextUsesSameCandidatesAsFallback() {
        let upcoming = [Track(id: 10), Track(id: 20)]
        let saved = [Track(id: 10), Track(id: 30), Track(id: 40)]
        let cases: [Set<Int>] = [[], [10], [10, 30], [20], [40]]
        for ids in cases {
            let list = PlayerController.offlineQueue(upcoming: upcoming, saved: saved,
                                                     excluding: 10, isPlayable: ids.contains)
            XCTAssertEqual(PlayerController.hasOfflineNext(upcoming: upcoming, saved: saved.map(\.id),
                                                           excluding: 10, isPlayable: ids.contains), !list.isEmpty)
        }
    }

    func testNextSkipsDeletedFilesAndWrapsOnlyToAnotherPlayableTrack() {
        var queue = LocalPlaybackQueue(tracks: [Track(id: 1), Track(id: 2), Track(id: 3)],
                                       automatic: true)
        XCTAssertEqual(queue.nextIndex { $0 != 2 }, 2)
        _ = queue.select(2)
        XCTAssertEqual(queue.nextIndex { $0 != 2 }, 0)
        XCTAssertNil(queue.nextIndex { $0 == 3 })
    }

    func testWatchdogCoversPreparationAndBufferingButNotPauseOrPlayback() {
        for preparing in [true, false] {
            func due(_ seconds: Double, online: Bool, playing: Bool = true) -> Bool {
                StallAction.shouldCheck(preparing: preparing, buffering: !preparing, wantsPlayback: playing,
                                        online: online, elapsed: seconds)
            }
            XCTAssertFalse(due(3, online: false))
            XCTAssertTrue(due(4, online: false))
            XCTAssertFalse(due(4, online: true))
            XCTAssertTrue(due(8, online: true))
            XCTAssertTrue(due(12, online: true))
            XCTAssertFalse(due(24, online: true, playing: false))
        }
        XCTAssertFalse(StallAction.shouldCheck(preparing: false, buffering: false, wantsPlayback: true,
                                               online: true, elapsed: 30))
    }

    func testStallWithWiFiRetriesHealthAndBoundsSilentStream() {
        XCTAssertEqual(stall(healthy: true, idle: 8), .wait)
        XCTAssertEqual(stall(healthy: false, idle: 12), .tryFallback)
        XCTAssertEqual(stall(healthy: true, idle: 23), .wait)
        XCTAssertEqual(stall(healthy: true, idle: 24), .tryFallback)
        XCTAssertEqual(stall(healthy: true, idle: 1), .wait)
        XCTAssertEqual(stall(healthy: true, idle: 8, changed: true), .tryFallback)
    }

    func testWatchdogHonorsHTTPRejectionsAndNetworkFailures() {
        XCTAssertEqual(stall(.rejected, healthy: false, idle: 30), .stop)
        XCTAssertEqual(stall(.unavailable, healthy: nil, idle: 8), .tryFallback)
        XCTAssertEqual(stall(healthy: nil, idle: 4, online: false), .offline)
    }

    func testClockFollowsPlayerRatherThanPath() {
        XCTAssertTrue(PlaybackClock.shouldAdvance(status: .playing, seeking: false))
        XCTAssertFalse(PlaybackClock.shouldAdvance(status: .playing, seeking: true))
        XCTAssertFalse(PlaybackClock.shouldAdvance(status: .paused, seeking: false))
        XCTAssertFalse(PlaybackClock.shouldAdvance(status: .waitingToPlayAtSpecifiedRate, seeking: false))
    }

    private func end(_ queue: LocalPlaybackQueue, online: Bool) -> RepeatAction {
        RepeatAction.atEnd(enabled: true, fading: false, offline: true, online: online,
                           supported: true, returningToRadio: queue.canReturn(online: online))
    }

    private func stall(_ failure: StreamFailure = .media, healthy: Bool?, idle: TimeInterval,
                       online: Bool = true, changed: Bool = false) -> StallAction {
        StallAction.decide(online: online, failure: failure, healthy: healthy, idle: idle, serverChanged: changed)
    }
}
