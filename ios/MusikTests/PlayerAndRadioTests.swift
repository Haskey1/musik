import AVFoundation
import UIKit
import XCTest
@testable import Musik

final class PlayerAndRadioTests: XCTestCase {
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
