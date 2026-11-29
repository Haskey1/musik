import Accelerate
import AVFoundation
import Foundation
import MediaToolbox
import QuartzCore
import os

/// Six-band equalizer for AVPlayer.
///
/// AVPlayer has no EQ of its own, so each player item gets an audio processing tap
/// (`MTAudioProcessingTap`): the decoded audio passes through a cascade of biquad
/// filters (vDSP) before it reaches the output. Works for files on the phone and for
/// the HTTP stream alike. Settings are kept in UserDefaults.
@MainActor
final class Equalizer: ObservableObject {
    static let shared = Equalizer()

    /// Band centres, Hz — the same as Yandex Music's equalizer.
    nonisolated static let bands: [Double] = [60, 150, 400, 1_000, 2_400, 15_000]
    nonisolated static let range: ClosedRange<Double> = -12...12

    struct Preset: Identifiable, Hashable {
        let id: String
        let name: String
        let gains: [Double]
    }

    static let custom = "custom"
    static let presets: [Preset] = [
        Preset(id: "flat", name: "По умолчанию", gains: [0, 0, 0, 0, 0, 0]),
        Preset(id: "classical", name: "Классическая музыка", gains: [3, 2, 0, 0, 2, 4]),
        Preset(id: "club", name: "Клубная музыка", gains: [4, 3, 1, 0, 2, 3]),
        Preset(id: "dance", name: "Танцевальная музыка", gains: [6, 4, 0, -1, 2, 3]),
        Preset(id: "bass", name: "Усиление НЧ", gains: [7, 5, 2, 0, 0, 0]),
        Preset(id: "bassTreble", name: "Усиление НЧ и ВЧ", gains: [6, 4, 0, -1, 3, 6]),
        Preset(id: "treble", name: "Усиление ВЧ", gains: [0, 0, 0, 1, 4, 7]),
        Preset(id: "laptop", name: "Колонки ноутбука", gains: [5, 4, 1, 0, 2, 3]),
        Preset(id: "headphones", name: "Наушники", gains: [3, 2, -1, 0, 2, 4]),
        Preset(id: "vocal", name: "Вокал", gains: [-2, -1, 2, 4, 3, 0]),
        Preset(id: "rock", name: "Рок", gains: [4, 2, -2, -1, 2, 4]),
        Preset(id: "hiphop", name: "Хип-хоп", gains: [6, 4, 0, 1, -1, 2]),
    ]

    @Published var enabled: Bool { didSet { save() } }
    @Published private(set) var gains: [Double]
    @Published private(set) var presetId: String

    private let defaults = UserDefaults.standard

    private init() {
        enabled = defaults.object(forKey: "eq.enabled") as? Bool ?? false
        let stored = defaults.array(forKey: "eq.gains") as? [Double] ?? []
        gains = stored.count == Self.bands.count ? stored : Array(repeating: 0, count: Self.bands.count)
        presetId = defaults.string(forKey: "eq.preset") ?? "flat"
        EQState.shared.update(enabled: enabled, gains: gains)
    }

    func apply(_ preset: Preset) {
        gains = preset.gains
        presetId = preset.id
        if !enabled { enabled = true } else { save() }
    }

    /// Dragging a point: the setting becomes «Своя настройка».
    func setGain(_ value: Double, band: Int) {
        guard gains.indices.contains(band) else { return }
        let v = (value * 2).rounded() / 2   // half-dB steps
        guard v != gains[band] else { return }
        gains[band] = min(max(v, Self.range.lowerBound), Self.range.upperBound)
        presetId = Self.custom
        if !enabled { enabled = true } else { save() }
    }

    private func save() {
        defaults.set(enabled, forKey: "eq.enabled")
        defaults.set(gains, forKey: "eq.gains")
        defaults.set(presetId, forKey: "eq.preset")
        EQState.shared.update(enabled: enabled, gains: gains)
    }

    // MARK: Attaching to playback

    /// Adds the processing tap to a player item. The audio track of a stream is known
    /// only after the asset loads, so this finishes asynchronously; the tap is always
    /// there and simply passes audio through while the equalizer is off.
    nonisolated static func attach(to item: AVPlayerItem, meter: PlaybackAudioMeter) {
        let asset = item.asset
        Task {
            guard let track = try? await asset.loadTracks(withMediaType: .audio).first,
                  let tap = makeTap(meter: meter) else { return }
            let params = AVMutableAudioMixInputParameters(track: track)
            params.audioTapProcessor = tap
            let mix = AVMutableAudioMix()
            mix.inputParameters = [params]
            await MainActor.run { item.audioMix = mix }
        }
    }

    nonisolated private static func makeTap(meter: PlaybackAudioMeter) -> MTAudioProcessingTap? {
        let context = TapContext(meter: meter)
        var callbacks = MTAudioProcessingTapCallbacks(
            version: Int32(kMTAudioProcessingTapCallbacksVersion_0),
            clientInfo: UnsafeMutableRawPointer(Unmanaged.passRetained(context).toOpaque()),
            init: tapInit,
            finalize: tapFinalize,
            prepare: tapPrepare,
            unprepare: tapUnprepare,
            process: tapProcess
        )
        let flags = MTAudioProcessingTapCreationFlags(kMTAudioProcessingTapCreationFlag_PostEffects)
        let (status, tap) = createTapOutput { output in
            MTAudioProcessingTapCreate(kCFAllocatorDefault, &callbacks, flags, output)
        }
        guard status == noErr, let tap else {
            Unmanaged<TapContext>.fromOpaque(callbacks.clientInfo!).release()
            return nil
        }
        return ownedTap(tap)
    }

    // Let the SDK infer its output type. Older SDKs expose an unmanaged
    // result, while newer SDKs import the retained output as a managed object.
    nonisolated private static func createTapOutput<T>(
        _ create: (UnsafeMutablePointer<T?>) -> OSStatus
    ) -> (OSStatus, T?) {
        var tap: T?
        let status = create(&tap)
        return (status, tap)
    }

    nonisolated private static func ownedTap(_ tap: MTAudioProcessingTap) -> MTAudioProcessingTap {
        tap
    }

    nonisolated private static func ownedTap(_ tap: Unmanaged<MTAudioProcessingTap>) -> MTAudioProcessingTap {
        tap.takeRetainedValue()
    }
}

// MARK: - Shared state read by the audio thread

/// Gains as the audio thread sees them, behind a lock; `version` tells taps to rebuild
/// their filters.
final class EQState: @unchecked Sendable {
    static let shared = EQState()

    private var lock = os_unfair_lock()
    private var enabled = false
    private var gains: [Double] = Array(repeating: 0, count: Equalizer.bands.count)
    private var version = 0

    func update(enabled: Bool, gains: [Double]) {
        os_unfair_lock_lock(&lock)
        self.enabled = enabled
        self.gains = gains
        version += 1
        os_unfair_lock_unlock(&lock)
    }

    func snapshot() -> (enabled: Bool, gains: [Double], version: Int) {
        os_unfair_lock_lock(&lock)
        defer { os_unfair_lock_unlock(&lock) }
        return (enabled, gains, version)
    }
}

struct PlaybackAudioLevels: Sendable {
    var level: Float = 0
    var bass: Float = 0

    /// Smooth the visual envelope. Kicks rise a little faster than the full signal,
    /// and both dim more slowly so the light lingers between beats.
    func easing(toward sample: Self, elapsed: Float) -> Self {
        guard elapsed > 0 else { return self }
        func blend(_ previous: Float, _ next: Float, attack: Float, release: Float) -> Float {
            let timeConstant = next > previous ? attack : release
            return next + (previous - next) * exp(-elapsed / timeConstant)
        }
        return Self(level: blend(level, sample.level, attack: 0.12, release: 0.34),
                    bass: blend(bass, sample.bass, attack: 0.085, release: 0.27))
    }
}

/// One meter per item. Visible frames request samples briefly, and the audio callback
/// skips metering if nobody is reading or if the shared state is momentarily locked.
final class PlaybackAudioMeter: @unchecked Sendable {
    private static let sampleGrace: Float = 0.065
    private var lock = os_unfair_lock()
    private var requestedUntil: CFTimeInterval = 0
    private var sampledAt: CFTimeInterval = 0
    private var levels = PlaybackAudioLevels()

    func read(requestSamples: Bool, at now: CFTimeInterval = CACurrentMediaTime()) -> PlaybackAudioLevels {
        os_unfair_lock_lock(&lock)
        defer { os_unfair_lock_unlock(&lock) }
        // A passive frame must not cancel another view's request for the same item.
        if requestSamples { requestedUntil = now + 0.15 }
        let quietTime = Float(now - sampledAt) - Self.sampleGrace
        return levels.easing(toward: PlaybackAudioLevels(), elapsed: quietTime)
    }

    func isRequested(at now: CFTimeInterval) -> Bool {
        guard os_unfair_lock_trylock(&lock) else { return false }
        defer { os_unfair_lock_unlock(&lock) }
        return now < requestedUntil
    }

    fileprivate func publish(_ sample: PlaybackAudioLevels, at now: CFTimeInterval) {
        guard os_unfair_lock_trylock(&lock) else { return }
        defer { os_unfair_lock_unlock(&lock) }
        guard now < requestedUntil else { return }
        let elapsed = Float(max(0, now - sampledAt))
        let aged = levels.easing(toward: PlaybackAudioLevels(), elapsed: elapsed - Self.sampleGrace)
        levels = aged.easing(toward: sample, elapsed: min(elapsed, 1.0 / 20))
        sampledAt = now
    }
}

// MARK: - Tap

/// Per-item filter state: one cascade of six biquads per channel.
final class TapContext {
    let meter: PlaybackAudioMeter
    var sampleRate: Double = 44_100
    var channels = 2
    var supported = false
    var version = -1
    var active = false
    var setup: vDSP_biquad_Setup?
    var delays: [[Float]] = []
    var preamp: Float = 1
    var sampleStride = 0
    private var bassCoefficient: Float = 0
    private var leftBass: Float = 0
    private var rightBass: Float = 0

    init(meter: PlaybackAudioMeter) {
        self.meter = meter
    }

    func resetMeter() {
        leftBass = 0
        rightBass = 0
        // The meter samples every fourth PCM frame. A one-pole low-pass emphasises kicks.
        bassCoefficient = Float(1 - exp(-2 * .pi * 145 * 4 / sampleRate))
    }

    deinit {
        if let setup { vDSP_biquad_DestroySetup(setup) }
    }

    func rebuildIfNeeded() {
        let state = EQState.shared.snapshot()
        guard state.version != version else { return }
        version = state.version
        active = state.enabled && state.gains.contains { abs($0) >= 0.25 }
        if let setup { vDSP_biquad_DestroySetup(setup) }
        setup = nil
        guard active else { return }
        var coefficients: [Double] = []
        for (i, freq) in Equalizer.bands.enumerated() {
            let f = min(freq, sampleRate * 0.45)
            let kind: Biquad.Kind = i == 0 ? .lowShelf : (i == Equalizer.bands.count - 1 ? .highShelf : .peak)
            coefficients += Biquad.coefficients(kind, frequency: f, gainDB: state.gains[i],
                                                q: 1.0, sampleRate: sampleRate)
        }
        setup = vDSP_biquad_CreateSetup(coefficients, vDSP_Length(Equalizer.bands.count))
        delays = Array(repeating: Array(repeating: 0, count: 2 * Equalizer.bands.count + 2), count: channels)
        // leave headroom for boosts so loud tracks do not clip
        let boost = max(state.gains.max() ?? 0, 0)
        preamp = Float(pow(10, -boost / 20))
    }

    func process(_ list: UnsafeMutablePointer<AudioBufferList>, frames: Int) {
        guard supported else { return }
        rebuildIfNeeded()
        guard active, let setup else { return }
        let buffers = UnsafeMutableAudioBufferListPointer(list)
        for (ch, buffer) in buffers.enumerated() where ch < delays.count {
            guard let data = buffer.mData?.assumingMemoryBound(to: Float.self) else { continue }
            let n = vDSP_Length(min(frames, Int(buffer.mDataByteSize) / MemoryLayout<Float>.size))
            var gain = preamp
            vDSP_vsmul(data, 1, &gain, data, 1, n)
            delays[ch].withUnsafeMutableBufferPointer { delay in
                vDSP_biquad(setup, delay.baseAddress!, data, 1, data, 1, n)
            }
        }
    }

    func measure(_ list: UnsafeMutablePointer<AudioBufferList>, frames: Int) {
        guard sampleStride > 0, frames > 0 else { return }
        let now = CACurrentMediaTime()
        guard meter.isRequested(at: now) else { return }
        let buffers = UnsafeMutableAudioBufferListPointer(list)
        guard !buffers.isEmpty else { return }
        let interleaved = sampleStride > 1
        let channelCount = min(2, interleaved ? sampleStride : buffers.count)
        var energy: Float = 0
        var bassEnergy: Float = 0
        var count = 0
        for channel in 0..<channelCount {
            let buffer = buffers[interleaved ? 0 : channel]
            guard let samples = buffer.mData?.assumingMemoryBound(to: Float.self) else { continue }
            let frameCount = min(frames, Int(buffer.mDataByteSize) / (MemoryLayout<Float>.size * sampleStride))
            let offset = interleaved ? channel : 0
            var low = channel == 0 ? leftBass : rightBass
            for frame in stride(from: 0, to: frameCount, by: 4) {
                let sample = samples[frame * sampleStride + offset]
                low += (sample - low) * bassCoefficient
                energy += sample * sample
                bassEnergy += low * low
                count += 1
            }
            let nextLow = low.isFinite ? low : 0
            if channel == 0 { leftBass = nextLow } else { rightBass = nextLow }
        }
        guard count > 0, energy.isFinite, bassEnergy.isFinite else { return }
        let level = max(0, min(1, (sqrt(energy / Float(count)) - 0.012) * 2.7))
        let bass = max(0, min(1, (sqrt(bassEnergy / Float(count)) - 0.01) * 3.3))
        meter.publish(PlaybackAudioLevels(level: level, bass: bass), at: now)
    }
}

private let tapInit: MTAudioProcessingTapInitCallback = { _, clientInfo, storageOut in
    storageOut.pointee = clientInfo
}

private let tapFinalize: MTAudioProcessingTapFinalizeCallback = { tap in
    Unmanaged<TapContext>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).release()
}

private let tapPrepare: MTAudioProcessingTapPrepareCallback = { tap, _, format in
    let ctx = Unmanaged<TapContext>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
    let f = format.pointee
    ctx.sampleRate = f.mSampleRate
    ctx.channels = Int(f.mChannelsPerFrame)
    let floatPCM = f.mFormatID == kAudioFormatLinearPCM
        && f.mFormatFlags & kAudioFormatFlagIsFloat != 0
        && f.mBitsPerChannel == 32
    let planar = f.mFormatFlags & kAudioFormatFlagIsNonInterleaved != 0
    ctx.supported = floatPCM && planar
    ctx.sampleStride = floatPCM ? Int(f.mBytesPerFrame) / MemoryLayout<Float>.size : 0
    ctx.resetMeter()
    ctx.version = -1
}

private let tapUnprepare: MTAudioProcessingTapUnprepareCallback = { _ in }

private let tapProcess: MTAudioProcessingTapProcessCallback = { tap, frames, _, bufferList, framesOut, flagsOut in
    let status = MTAudioProcessingTapGetSourceAudio(tap, frames, bufferList, flagsOut, nil, framesOut)
    guard status == noErr else { return }
    let ctx = Unmanaged<TapContext>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
    let count = Int(framesOut.pointee)
    ctx.process(bufferList, frames: count)
    ctx.measure(bufferList, frames: count)
}

// MARK: - Filter maths

/// RBJ "Audio EQ Cookbook" biquads, normalised for vDSP: [b0, b1, b2, a1, a2].
enum Biquad {
    enum Kind { case peak, lowShelf, highShelf }

    static func coefficients(_ kind: Kind, frequency: Double, gainDB: Double, q: Double,
                             sampleRate: Double) -> [Double] {
        let a = pow(10, gainDB / 40)
        let w0 = 2 * Double.pi * frequency / sampleRate
        let cosw = cos(w0), sinw = sin(w0)
        var b0, b1, b2, a0, a1, a2: Double
        switch kind {
        case .peak:
            let alpha = sinw / (2 * q)
            b0 = 1 + alpha * a; b1 = -2 * cosw; b2 = 1 - alpha * a
            a0 = 1 + alpha / a; a1 = -2 * cosw; a2 = 1 - alpha / a
        case .lowShelf:
            let alpha = sinw / 2 * sqrt(2)   // shelf slope S = 1
            let s = 2 * sqrt(a) * alpha
            b0 = a * ((a + 1) - (a - 1) * cosw + s)
            b1 = 2 * a * ((a - 1) - (a + 1) * cosw)
            b2 = a * ((a + 1) - (a - 1) * cosw - s)
            a0 = (a + 1) + (a - 1) * cosw + s
            a1 = -2 * ((a - 1) + (a + 1) * cosw)
            a2 = (a + 1) + (a - 1) * cosw - s
        case .highShelf:
            let alpha = sinw / 2 * sqrt(2)
            let s = 2 * sqrt(a) * alpha
            b0 = a * ((a + 1) + (a - 1) * cosw + s)
            b1 = -2 * a * ((a - 1) + (a + 1) * cosw)
            b2 = a * ((a + 1) + (a - 1) * cosw - s)
            a0 = (a + 1) - (a - 1) * cosw + s
            a1 = 2 * ((a - 1) - (a + 1) * cosw)
            a2 = (a + 1) - (a - 1) * cosw - s
        }
        return [b0 / a0, b1 / a0, b2 / a0, a1 / a0, a2 / a0]
    }

    /// Gain in dB of the whole cascade at `frequency` — for drawing the curve.
    static func response(gains: [Double], at frequency: Double, sampleRate: Double = 44_100) -> Double {
        var total = 0.0
        for (i, f0) in Equalizer.bands.enumerated() {
            let kind: Kind = i == 0 ? .lowShelf : (i == Equalizer.bands.count - 1 ? .highShelf : .peak)
            let c = coefficients(kind, frequency: f0, gainDB: gains[i], q: 1, sampleRate: sampleRate)
            let w = 2 * Double.pi * frequency / sampleRate
            // |H(e^jw)|² from the numerator and denominator polynomials
            func mag2(_ p0: Double, _ p1: Double, _ p2: Double) -> Double {
                let re = p0 + p1 * cos(w) + p2 * cos(2 * w)
                let im = -(p1 * sin(w) + p2 * sin(2 * w))
                return re * re + im * im
            }
            total += 10 * log10(mag2(c[0], c[1], c[2]) / mag2(1, c[3], c[4]))
        }
        return total
    }
}
