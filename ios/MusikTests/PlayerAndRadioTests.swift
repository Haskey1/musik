import AVFoundation
import UIKit
import XCTest
@testable import Musik

final class PlayerAndRadioTests: XCTestCase {
    func testHomeMistHasFourDepthSlicesInEachAppearance() throws {
        let bundle = Bundle(for: HomeMistInput.self)
        for appearance in [UIUserInterfaceStyle.light, .dark] {
            let traits = UITraitCollection(userInterfaceStyle: appearance)
            let image = try XCTUnwrap(UIImage(named: "HomeMistVolume", in: bundle, compatibleWith: traits))
            let atlas = try XCTUnwrap(image.cgImage)
            XCTAssertEqual(atlas.width, 1536)
            XCTAssertEqual(atlas.height, 896)
            var bytes = [UInt8](repeating: 0, count: 96 * 56 * 4)
            try bytes.withUnsafeMutableBytes { buffer in
                let flags = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
                let context = try XCTUnwrap(CGContext(data: buffer.baseAddress, width: 96, height: 56,
                                                      bitsPerComponent: 8, bytesPerRow: 96 * 4,
                                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: flags))
                context.draw(atlas, in: CGRect(x: 0, y: 0, width: 96, height: 56))
            }
            for tile in 0..<4 {
                var peak: UInt8 = 0
                let start = (tile / 2) * 28 * 96 + (tile % 2) * 48
                for y in 0..<28 {
                    for x in 0..<48 { peak = max(peak, bytes[4 * (start + y * 96 + x) + 3]) }
                }
                XCTAssertGreaterThan(peak, 96, "Missing mist in slice \(tile)")
            }
        }
    }

    func testMistFollowsBothDirectionsAndSettlesAfterCancellation() {
        var flow = HomeMistInput.Flow()
        flow.update(target: 0, time: 0)
        flow.update(target: 0.6, time: 0.05)
        let outward = HomeMistInput.Frame(pageProgress: 0.4, flow: flow)
        XCTAssertGreaterThan(outward.current, 0)
        XCTAssertGreaterThan(flow.position, 0)
        XCTAssertLessThan(flow.position, outward.travel)

        flow.update(target: 0, time: 0.15)
        XCTAssertLessThan(HomeMistInput.Frame(pageProgress: 1, flow: flow).current, 0)
        for i in 4...20 { flow.update(target: 0, time: Double(i) / 20) }
        XCTAssertEqual(flow.position, 0, accuracy: 0.001)
        XCTAssertEqual(flow.velocity, 0, accuracy: 0.01)
    }

    func testMistInertiaIsTimeBasedAndDoesNotReplayAfterPause() {
        var positions: [CGFloat] = []
        for fps in [20, 30, 60] {
            var flow = HomeMistInput.Flow()
            flow.update(target: 0, time: 0)
            for i in 1...(fps / 5) { flow.update(target: 1, time: Double(i) / Double(fps)) }
            positions.append(flow.position)
            flow.update(target: 0.35, time: 2)
            XCTAssertEqual(flow.position, 0.35)
            XCTAssertEqual(flow.velocity, 0)
        }
        XCTAssertGreaterThan(positions[0], 0.9)
        XCTAssertEqual(positions[0], positions[1], accuracy: 0.0001)
        XCTAssertEqual(positions[1], positions[2], accuracy: 0.0001)
    }

    func testMiniPlayerCompensatesOnlyForMissingBottomInset() {
        XCTAssertEqual(MiniPlayerLayout.overlap(viewportBottom: 849, playerTop: nil), 0)
        XCTAssertEqual(MiniPlayerLayout.overlap(viewportBottom: 781, playerTop: 781), 0)
        XCTAssertEqual(MiniPlayerLayout.overlap(viewportBottom: 760, playerTop: 781), 0)
        XCTAssertEqual(MiniPlayerLayout.overlap(viewportBottom: 849, playerTop: 781), 68)
        XCTAssertEqual(MiniPlayerLayout.overlap(viewportBottom: 849, playerTop: 695), 154)
    }

    func testRadioAdaptationFieldsAreOptionalOnOlderServers() throws {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let legacy = Data("{}".utf8)
        XCTAssertNil(try decoder.decode(Profile.self, from: legacy).autoMood)
        XCTAssertNil(try decoder.decode(PlayPayload.self, from: legacy).radioMood)
        XCTAssertNil(try decoder.decode(EventResult.self, from: legacy).radioMood)
        let settings = Data(#"{"adaptive_rotation":true,"auto_mood":false}"#.utf8)
        let profile = try decoder.decode(Profile.self, from: settings)
        XCTAssertEqual(profile.adaptiveRotation, true)
        XCTAssertEqual(profile.autoMood, false)
        let payload = Data(#"{"personal_radio":true,"radio_mood":"calm"}"#.utf8)
        XCTAssertEqual(try decoder.decode(PlayPayload.self, from: payload).radioMood, "calm")
        XCTAssertEqual(try decoder.decode(EventResult.self, from: payload).radioMood, "calm")
    }

    func testMistPageSweepPeaksBetweenPagesAndClampsBounce() {
        for width: CGFloat in [320, 393, 768] {
            for fraction: CGFloat in [-0.2, 0, 0.5, 1, 1.2] {
                let progress = HomeMistInput.Frame.progress(offset: fraction * width, pageWidth: width)
                let frame = HomeMistInput.Frame(pageProgress: progress)
                XCTAssertEqual(frame.pageSweep, fraction == 0.5 ? 1 : 0, accuracy: 0.001)
            }
        }
    }

    func testPortraitParallaxIsSmallerThanMistAndReturnsToCenter() {
        let tilt = CGSize(width: 1, height: -1)
        let offset = HomeMistInput.Frame.portraitOffset(tilt: tilt, span: 390)
        XCTAssertEqual(offset.width, 14.04, accuracy: 0.01)
        XCTAssertEqual(offset.height, -10.92, accuracy: 0.01)
        XCTAssertEqual(HomeMistInput.Frame.portraitOffset(tilt: .zero, span: 390), .zero)
    }

    func testMistTouchFadesAndExpires() {
        XCTAssertEqual(HomeMistInput.Frame.touchStrength(after: -0.01), 1)
        XCTAssertEqual(HomeMistInput.Frame.touchStrength(after: 0.425), 0.25, accuracy: 0.001)
        XCTAssertEqual(HomeMistInput.Frame.touchStrength(after: 0.85), 0)
        XCTAssertEqual(HomeMistInput.Frame.touchStrength(after: 5), 0)
    }

    func testMistTiltUsesRelativePositionAndClampsBothAxes() {
        let origin = CGPoint(x: -0.1, y: 0.2)
        XCTAssertEqual(HomeMistInput.Frame.target(from: origin, to: origin), .zero)
        let target = HomeMistInput.Frame.target(from: origin, to: CGPoint(x: 0.8, y: -1))
        XCTAssertEqual(target, CGSize(width: 1, height: -1))
    }

    @MainActor
    func testStartReportRetriesOriginalBodyAfterRequestOrResponseLoss() async {
        for committedBeforeLoss in [false, true] {
            let report = PlaybackStartReport(sessionID: "s", impressionID: "A1", occurrence: 1,
                                             body: ["event_id": "start-1", "track_id": 11,
                                                    "session_id": "s", "impression_id": "A1"])
            var requests: [[String: Any]] = []
            var recorded: Set<String> = []
            var writes = 0
            let send: @MainActor ([String: Any]) async throws -> EventResult = { body in
                requests.append(body)
                guard let id = body["event_id"] as? String else {
                    throw URLError(.badServerResponse)
                }
                if requests.count == 1 && !committedBeforeLoss {
                    throw URLError(.networkConnectionLost)
                }
                if recorded.insert(id).inserted { writes += 1 }
                if requests.count == 1 { throw URLError(.networkConnectionLost) }
                return EventResult(sessionId: "s")
            }
            await report.send(using: send)?.value
            XCTAssertFalse(report.acknowledged)
            XCTAssertEqual(writes, committedBeforeLoss ? 1 : 0)
            await report.send(using: send)?.value
            XCTAssertTrue(report.acknowledged)
            XCTAssertEqual(writes, 1)
            XCTAssertEqual(requests.count, 2)
            XCTAssertTrue(NSDictionary(dictionary: requests[0]).isEqual(NSDictionary(dictionary: requests[1])))
            XCTAssertNil(report.send(using: send))
        }
    }

    @MainActor
    func testInFlightStartDoesNotAcknowledgeReplacementOccurrence() async {
        let report = PlaybackStartReport(sessionID: "s", impressionID: "A1", occurrence: 1,
                                         body: ["event_id": "start-1"])
        let replacement = PlaybackStartReport(sessionID: "s", impressionID: "A2", occurrence: 2,
                                              body: ["event_id": "start-2"])
        var response: CheckedContinuation<EventResult, Never>?
        let (started, signal) = AsyncStream<Void>.makeStream()
        let task = report.send { _ in
            await withCheckedContinuation { continuation in
                response = continuation
                signal.yield(())
            }
        }
        var iterator = started.makeAsyncIterator()
        _ = await iterator.next()
        signal.finish()
        XCTAssertFalse(report.matches(sessionID: "s", impressionID: "A2", occurrence: 2))
        report.cancel()
        response?.resume(returning: EventResult(sessionId: "s"))
        await task?.value
        XCTAssertFalse(report.acknowledged)
        XCTAssertFalse(replacement.acknowledged)
        await replacement.send { _ in EventResult(sessionId: "s") }?.value
        XCTAssertTrue(replacement.acknowledged)
    }

    @MainActor
    func testStartReportAcceptsLegacyResponseWithoutPlaybackV2OrImpression() async throws {
        let report = PlaybackStartReport(sessionID: "legacy", impressionID: nil, occurrence: 1,
                                         body: ["event_id": "start", "session_id": "legacy", "track_id": 11])
        let response = try JSONDecoder().decode(EventResult.self, from: Data(#"{"ok":true,"current":11}"#.utf8))
        await report.send { body in
            XCTAssertNil(body["impression_id"])
            return response
        }?.value
        XCTAssertTrue(report.acknowledged)
        XCTAssertTrue(report.matches(sessionID: "legacy", impressionID: nil, occurrence: 1))
        XCTAssertFalse(report.matches(sessionID: "legacy", impressionID: nil, occurrence: 2))
    }

    func testRadioAnchorFields() throws {
        for (anchor, expected) in [
            (RadioAnchor.artist("A"), ["seed_artist": "A"]),
            (.album("Live", artist: "A"), ["seed_album": "Live", "seed_artist": "A"]),
            (.album("Live", artist: "B"), ["seed_album": "Live", "seed_artist": "B"]),
            (.album("Live", artist: nil), ["seed_album": "Live"])
        ] {
            XCTAssertEqual(anchor.body as? [String: String], expected)
        }
        XCTAssertEqual(RadioAnchor.track(42).body as? [String: Int], ["seed_track_id": 42])
    }

    func testJumpIdentifiesOccurrencesAndPreservesRadioContract() {
        func jump(_ index: Int, id: Int = 11, current: Int = 0, fixed: Bool = true) -> [String: Any]? {
            QueueJump.body(session: "s", track: id, index: index, fixed: fixed,
                           currentIndex: current, currentID: 11)
        }
        XCTAssertNil(jump(0))
        XCTAssertEqual(jump(2)?["index"] as? Int, 2)
        XCTAssertNil(jump(2)?["track_id"])
        XCTAssertEqual(jump(1)?["index"] as? Int, 1)
        XCTAssertEqual(jump(0, current: 2)?["index"] as? Int, 0)
        XCTAssertEqual(jump(0, id: 22, fixed: false)?["track_id"] as? Int, 22)
        XCTAssertNil(jump(1, fixed: false))
        let list = [11, 22, 11, 33].map { Track(id: $0) }
        XCTAssertTrue(QueueJump.canJumpOffline(list, current: 0, index: 2, id: 11))
        XCTAssertFalse(QueueJump.canJumpOffline(list, current: 2, index: 2, id: 11))
        XCTAssertFalse(QueueJump.canJumpOffline(list, current: 0, index: 1, id: 11))
    }

    func testRepeatRequiresServerSupportAndDoesNotInterruptCrossfade() {
        func action(_ enabled: Bool = true, fading: Bool = false, offline: Bool = false,
                    online: Bool = true, supported: Bool = true) -> RepeatAction {
            RepeatAction.atEnd(enabled: enabled, fading: fading, offline: offline,
                               online: online, supported: supported)
        }
        XCTAssertEqual(action(), .requestRepeat)
        XCTAssertEqual(action(false), .advance)
        XCTAssertEqual(action(fading: true), .advance)
        XCTAssertEqual(action(offline: true), .restartLocal)
        XCTAssertEqual(action(online: false), .rewind)
        XCTAssertEqual(action(supported: false), .rewind)
    }

    func testTransportFailureIsDifferentFromUnreadableAudio() {
        let wrapped = NSError(domain: AVFoundationErrorDomain, code: -11800,
                              userInfo: [NSUnderlyingErrorKey: URLError(.networkConnectionLost)])
        XCTAssertTrue(PlayerController.isNetworkError(wrapped))
        XCTAssertFalse(PlayerController.isNetworkError(URLError(.cannotDecodeContentData)))
        XCTAssertFalse(PlayerController.isNetworkError(URLError(.fileDoesNotExist)))
    }

    func testPlaybackFailureCallbacksAreBounded() {
        var failures = PlaybackFailures()
        for generation in 1...4 {
            XCTAssertTrue(failures.claim(generation))
            XCTAssertFalse(failures.claim(generation))
            XCTAssertEqual(failures.shouldAdvance(), generation <= 3)
        }
        failures.played()
        XCTAssertTrue(failures.shouldAdvance())
    }

    func testOfflineQueueKeepsPrefetchedTracksAheadOfSavedTracks() {
        let upcoming = [Track(id: 20), Track(id: 30)]
        let saved = [Track(id: 50), Track(id: 30), Track(id: 10), Track(id: 60)]
        let playable: Set<Int> = [10, 20, 30, 50]

        let queue = PlayerController.offlineQueue(upcoming: upcoming, saved: saved, excluding: 10) {
            playable.contains($0)
        }

        XCTAssertEqual(queue.map(\.id), [20, 30, 50])
    }

    func testOfflineQueueUsesSecondPrefetchedTrackWhenFirstDownloadIsIncomplete() {
        let queue = PlayerController.offlineQueue(upcoming: [Track(id: 20), Track(id: 30)],
                                                  saved: [], excluding: 10) { $0 == 30 }

        XCTAssertEqual(queue.map(\.id), [30])
    }

    func testRadioRecoverySkipsInterruptedAndLocallyPlayedTracks() {
        let payload = PlayPayload(current: Track(id: 10),
                                  queue: [QueueItem(trackId: 20), QueueItem(trackId: 30)])

        XCTAssertEqual(payload.recoveryTrackID(avoiding: [10, 20]), 30)
        XCTAssertEqual(payload.recoveryTrackID(avoiding: [20]), 10)
        XCTAssertNil(payload.recoveryTrackID(avoiding: [10, 20, 30]))
    }

    func testMiniPlayerAllowsItsOpenTapWhileCoverDoesNot() async throws {
        try await MainActor.run {
            let surface = PlayerPanSurface.Surface(frame: .zero)
            let tap = try XCTUnwrap(surface.gestureRecognizers?.compactMap { $0 as? UITapGestureRecognizer }.first)
            let pan = try XCTUnwrap(surface.gestureRecognizers?.compactMap { $0 as? UIPanGestureRecognizer }.first)

            XCTAssertFalse(tap.isEnabled)
            XCTAssertFalse(surface.gestureRecognizerShouldBegin(tap))
            surface.onTap = {}
            XCTAssertTrue(tap.isEnabled)
            XCTAssertTrue(surface.gestureRecognizerShouldBegin(tap))
            XCTAssertFalse(surface.gestureRecognizerShouldBegin(pan))
            surface.onTap = nil
            XCTAssertFalse(tap.isEnabled)
        }
    }

    func testRadioPaletteTransitionTakesShortestPathAcrossRed() {
        let start = Date(timeIntervalSinceReferenceDate: 10)
        let previous = MistPalette(tint: UIColor(hue: 0.95, saturation: 0.8, brightness: 0.7, alpha: 1))
        let target = MistPalette(tint: UIColor(hue: 0.05, saturation: 0.8, brightness: 0.7, alpha: 1))
        let transition = MistPaletteTransition(previous: previous, target: target, startedAt: start)

        XCTAssertEqual(transition.palette(at: start).primary, previous.primary, accuracy: 0.0001)
        let middleHue = transition.palette(at: start.addingTimeInterval(0.425)).primary
        XCTAssertLessThan(min(middleHue, 1 - middleHue), 0.0001)
        XCTAssertEqual(transition.palette(at: start.addingTimeInterval(1)).primary, target.primary, accuracy: 0.0001)
    }

    func testMistRetargetsFromVisiblePaletteWhenSkippingSlides() {
        let start = Date(timeIntervalSinceReferenceDate: 10)
        let first = MistPalette(primary: 0.08, secondary: 0.96)
        let next = MistPalette(primary: 0.49, secondary: 0.60)
        let last = MistPalette(primary: 0.72, secondary: 0.88)
        let transition = MistPaletteTransition(previous: first, target: next, startedAt: start)

        let mid = start.addingTimeInterval(0.4)
        let visible = transition.palette(at: mid)
        let interrupted = transition.moving(to: last, at: mid)

        XCTAssertEqual(interrupted.palette(at: mid).primary, visible.primary, accuracy: 0.0001)
        XCTAssertEqual(interrupted.palette(at: mid).secondary, visible.secondary, accuracy: 0.0001)
        XCTAssertEqual(interrupted.palette(at: mid.addingTimeInterval(1)).primary, last.primary, accuracy: 0.0001)
    }

    func testRadioLightAccentsBuildAndDecayOverSeveralFrames() {
        let quiet = PlaybackAudioLevels()
        let loud = PlaybackAudioLevels(level: 1, bass: 1)
        let firstFrame = quiet.easing(toward: loud, elapsed: 1.0 / 30)
        let accent = quiet.easing(toward: loud, elapsed: 0.16)
        let firstFrameAfter = accent.easing(toward: quiet, elapsed: 1.0 / 30)
        let settled = accent.easing(toward: quiet, elapsed: 1.5)

        XCTAssertLessThan(firstFrame.bass, 0.4)
        XCTAssertGreaterThan(firstFrame.bass, firstFrame.level)
        XCTAssertGreaterThan(accent.bass, 0.8)
        XCTAssertGreaterThan(firstFrameAfter.bass, accent.bass * 0.8)
        XCTAssertLessThan(settled.bass, 0.02)
        XCTAssertLessThan(settled.level, 0.02)
    }

    func testPassiveMistDoesNotCancelOtherCardsAudioSampling() {
        let meter = PlaybackAudioMeter()
        _ = meter.read(requestSamples: true, at: 10)
        _ = meter.read(requestSamples: false, at: 10.04)
        XCTAssertTrue(meter.isRequested(at: 10.10))

        _ = meter.read(requestSamples: true, at: 10.12)
        _ = meter.read(requestSamples: false, at: 10.16)
        XCTAssertTrue(meter.isRequested(at: 10.20))
        XCTAssertFalse(meter.isRequested(at: 10.30))
    }

    func testRecapLightFollowsClipTimeAndSeparatesBassFromLoudness() throws {
        let sampleRate = 24_000.0
        let length = AVAudioFrameCount(sampleRate * 2.6)
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: length))
        buffer.frameLength = length
        let samples = try XCTUnwrap(buffer.floatChannelData)[0]
        for frame in 0..<Int(length) {
            let time = Double(frame) / sampleRate
            let frequency: Double
            switch time {
            case 0.5..<1.05: frequency = 60
            case 1.4..<2.0: frequency = 1_800
            default: frequency = 0
            }
            samples[frame] = Float(0.25 * sin(2 * .pi * frequency * time))
        }

        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".caf")
        defer { try? FileManager.default.removeItem(at: url) }
        do {
            let output = try AVAudioFile(forWriting: url, settings: format.settings)
            try output.write(from: buffer)
        }
        let envelope = try XCTUnwrap(try RecapLightEnvelope(reading: url))
        let lowTone = envelope.levels(at: 0.95)
        let highTone = envelope.levels(at: 1.9)
        XCTAssertLessThan(envelope.levels(at: 0.3).level, 0.01)
        XCTAssertGreaterThan(lowTone.bass, 0.8)
        XCTAssertGreaterThan(highTone.level, 0.8)
        XCTAssertLessThan(highTone.bass, 0.35)
        XCTAssertLessThan(envelope.levels(at: 2.55).level, highTone.level * 0.35)
        XCTAssertEqual(envelope.levels(at: 3).level, 0)
    }
}
