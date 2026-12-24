import AVFoundation
import MediaPlayer
import XCTest
@testable import Musik

final class AudioEngineTests: XCTestCase {
    func testWrappedNetworkErrorAndHTTPPrecedence() {
        let wrapped = NSError(domain: AVFoundationErrorDomain, code: -11800,
                              userInfo: [NSUnderlyingErrorKey: URLError(.timedOut)])
        XCTAssertEqual(StreamFailure.classify(wrapped), .unavailable)
        for code in [401, 403, 404, 416, 429] {
            XCTAssertEqual(StreamFailure.classify(wrapped, http: code, log: 503), .rejected)
        }
        for code in [500, 502, 503, 504, 599] {
            XCTAssertEqual(StreamFailure.classify(nil, log: code), .unavailable)
        }
        XCTAssertEqual(StreamFailure.classify(URLError(.cannotDecodeContentData)), .media)
        XCTAssertEqual(StreamFailure.classify(NSError(domain: AVFoundationErrorDomain, code: -11800)), .media)
    }

    func testRecoveryDoesNotSwitchForLocalFilesOrClientErrors() {
        var attempts = 0
        func activate() -> Bool { attempts += 1; return attempts == 1 }
        XCTAssertEqual(StreamFailure.rejected.recovery(local: false, online: true, switchServer: activate), .stop)
        XCTAssertEqual(StreamFailure.unavailable.recovery(local: true, online: true, switchServer: activate), .advance)
        XCTAssertEqual(StreamFailure.media.recovery(local: false, online: true, switchServer: activate), .advance)
        XCTAssertEqual(StreamFailure.unavailable.recovery(local: false, online: false, switchServer: activate), .offline)
        XCTAssertEqual(attempts, 0)
        XCTAssertEqual(StreamFailure.unavailable.recovery(local: false, online: true, switchServer: activate), .retryFallback)
        XCTAssertEqual(StreamFailure.unavailable.recovery(local: false, online: true, switchServer: activate), .offline)
    }

    func testRedirectTrustIncludesPortAndScheme() {
        let base = URL(string: "http://library.test:8787")
        XCTAssertTrue(OriginPolicy.allows(base, URL(string: "http://library.test:8787/audio?q=mobile")))
        XCTAssertTrue(OriginPolicy.allows(URL(string: "https://library.test"), URL(string: "https://library.test:443/a")))
        for value in ["http://library.test/a", "https://library.test:8787", "http://library.test.attacker.test:8787",
                      "http://user@library.test:8787"] {
            XCTAssertFalse(OriginPolicy.allows(base, URL(string: value)))
        }
    }

    func testOfflineContainerUsesSignature() {
        let url = URL(fileURLWithPath: "/track")
        let adts = Data([0xff, 0xf1, 0x50, 0x80, 0x20, 0x1f, 0xfc])
        let mp4 = Data([0, 0, 0, 24]) + Data("ftypM4A ".utf8)
        XCTAssertEqual(OfflineStore.fileExtension(mime: "audio/aacp", url: url, prefix: adts), "aac")
        XCTAssertEqual(OfflineStore.fileExtension(mime: "audio/aac", url: url, prefix: mp4), "m4a")
        XCTAssertEqual(OfflineStore.fileExtension(mime: "audio/mpeg", url: url, prefix: Data([0xff, 0xfb])), "mp3")
        XCTAssertEqual(OfflineStore.fileExtension(mime: "audio/mp4", url: url), "m4a")
    }

    func testRouteLossOnlyPausesUnsafeTransition() {
        for port: AVAudioSession.Port in [.headphones, .bluetoothA2DP, .bluetoothHFP, .airPlay] {
            XCTAssertTrue(AudioSessionUse.shouldPause(reason: .oldDeviceUnavailable, previous: [port], current: [.builtInSpeaker]))
            XCTAssertFalse(AudioSessionUse.shouldPause(reason: .newDeviceAvailable, previous: [.builtInSpeaker], current: [port]))
        }
        XCTAssertFalse(AudioSessionUse.shouldPause(reason: .oldDeviceUnavailable, previous: [.bluetoothA2DP], current: [.airPlay]))
    }

    func testRangeResumeAndOpenEndedReads() {
        XCTAssertEqual(MediaStream.range(offset: 0, length: 2, current: 0), "bytes=0-1")
        XCTAssertEqual(MediaStream.range(offset: 1024, length: 512, current: 1100), "bytes=1100-1535")
        XCTAssertEqual(MediaStream.range(offset: 512, length: nil, current: 0), "bytes=512-")
        XCTAssertNil(MediaStream.range(offset: 0, length: 5, current: 5))
        XCTAssertNil(MediaStream.range(offset: .max, length: 5, current: 0))
    }

    func testEqualPowerTransition() {
        for step in -1...101 {
            let pair = PlayerController.fadeVolumes(Double(step) / 100)
            XCTAssertEqual(pair.out * pair.out + pair.incoming * pair.incoming, 1, accuracy: 0.00001)
        }
        XCTAssertEqual(PlayerController.fadeVolumes(0).out, 1)
        XCTAssertEqual(PlayerController.fadeVolumes(1).incoming, 1)
    }

    func testRemoteAcceptance() {
        func status(_ action: TransportAction, track: Bool = true, busy: Bool = false,
                    available: Bool = false) -> MPRemoteCommandHandlerStatus {
            action.status(hasTrack: track, busy: busy, playable: available, canNavigate: available,
                          canRate: available, seekable: available)
        }
        for action: TransportAction in [.play, .toggle, .pause, .seek, .next, .previous, .like, .dislike] {
            XCTAssertEqual(status(action, track: false), .noActionableNowPlayingItem)
            XCTAssertEqual(status(action, available: true), .success)
            XCTAssertEqual(status(action, busy: true), action == .pause ? .success : .commandFailed)
        }
        XCTAssertEqual(status(.next), .noSuchContent)
        XCTAssertEqual(status(.seek), .commandFailed)
        XCTAssertEqual(status(.dislike), .commandFailed)
    }

    func testRecapDoesNotRetryRejectedClipsOrEscapeThePlan() {
        XCTAssertEqual(RecapSoundtrack.candidate([4, 2, 1], excluding: [4]), 2)
        XCTAssertNil(RecapSoundtrack.candidate([4, 2, 1, 3, 5], excluding: [1, 2, 3, 4]))
    }

    func testCascadeHeadroom() async {
        let presets = await MainActor.run { Equalizer.presets.map(\.gains) }
        let boosted = Array(repeating: 12.0, count: 6)
        for rate in [22_050.0, 32_000, 44_100, 48_000, 96_000] {
            for gains in presets + [boosted, [0, 12, 12, 0, 0, 0], Array(repeating: -12, count: 6)] {
                let db = Biquad.headroom(Biquad.cascade(gains, rate: rate), rate: rate)
                XCTAssertTrue(db.isFinite)
                if gains.allSatisfy({ $0 <= 0 }) { XCTAssertEqual(db, 0, accuracy: 0.001) }
                for i in 0...512 {
                    let hz = rate * Double(i) / 1024
                    XCTAssertLessThanOrEqual(Biquad.response(gains: gains, at: hz, sampleRate: rate), db + 0.001)
                }
            }
        }
        XCTAssertGreaterThan(Biquad.headroom(Biquad.cascade(boosted, rate: 44_100), rate: 44_100), 12)
    }

    func testInterleavedStereoAndRepreparation() {
        let context = TapContext(meter: PlaybackAudioMeter())
        var format = AudioStreamBasicDescription()
        format.mFormatID = kAudioFormatLinearPCM
        format.mFormatFlags = kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked
        format.mSampleRate = 48_000
        format.mChannelsPerFrame = 2
        format.mBitsPerChannel = 32
        format.mBytesPerFrame = 8
        let box = FilterMailbox(rate: format.mSampleRate)
        box.offer([12, 12, 0, 0, 0, 0])
        context.initial = box
        context.prepare(format)
        XCTAssertTrue(context.supported)
        var samples = (0..<4096).map { $0.isMultiple(of: 2) ? Float(0.5) : 0 }
        func render() {
            samples.withUnsafeMutableBytes { raw in
                var list = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(
                    mNumberChannels: 2, mDataByteSize: UInt32(raw.count), mData: raw.baseAddress))
                context.process(&list, frames: 2048)
            }
        }
        render()
        XCTAssertNotEqual(samples[0], 0.5)
        box.offer([-12, -12, 0, 0, 0, 0])
        render()
        XCTAssertTrue(samples.allSatisfy { $0.isFinite })
        XCTAssertTrue(stride(from: 1, to: 4096, by: 2).allSatisfy { samples[$0] == 0 })
        format.mBitsPerChannel = 16
        context.prepare(format)
        let before = samples
        render()
        XCTAssertEqual(samples, before)
        format.mBitsPerChannel = 32
        format.mFormatFlags |= kAudioFormatFlagIsNonInterleaved
        format.mBytesPerFrame = 4
        format.mChannelsPerFrame = 1
        context.prepare(format)
        XCTAssertTrue(context.supported)
        XCTAssertEqual(context.sampleStride, 1)
    }
}
