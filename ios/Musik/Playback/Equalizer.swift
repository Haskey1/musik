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
    static func attach(to item: AVPlayerItem, meter: PlaybackAudioMeter) async {
        _ = shared
        guard let track = try? await item.asset.loadTracks(withMediaType: .audio).first,
              !Task.isCancelled else { return }
        let descriptions = try? await track.load(.formatDescriptions)
        let rate = descriptions?.first.flatMap { CMAudioFormatDescriptionGetStreamBasicDescription($0)?.pointee.mSampleRate }
        var initial: FilterMailbox?
        if let rate, (8_000...384_000).contains(rate) {
            initial = await EQState.shared.prepared(rate: rate)
        }
        guard !Task.isCancelled, let tap = makeTap(meter: meter, initial: initial) else { return }
        let params = AVMutableAudioMixInputParameters(track: track)
        params.audioTapProcessor = tap
        let mix = AVMutableAudioMix()
        mix.inputParameters = [params]
        item.audioMix = mix
    }

    nonisolated private static func makeTap(meter: PlaybackAudioMeter, initial: FilterMailbox?) -> MTAudioProcessingTap? {
        let context = TapContext(meter: meter)
        context.initial = initial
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

/// Build filters on the control queue or during tap preparation, never in tapProcess.
final class EQState: @unchecked Sendable {
    static let shared = EQState()
    private let queue = DispatchQueue(label: "musik.eq.control", qos: .userInitiated)
    private let taps = NSHashTable<FilterMailbox>.weakObjects()
    private var gains = Array(repeating: 0.0, count: Equalizer.bands.count)

    func update(enabled: Bool, gains: [Double]) {
        let values = Equalizer.bands.indices.map { i -> Double in
            guard enabled, gains.indices.contains(i), gains[i].isFinite else { return 0 }
            return min(12, max(-12, gains[i]))
        }
        queue.async {
            self.gains = values
            for tap in self.taps.allObjects { tap.offer(values) }
        }
    }

    func prepared(rate: Double) async -> FilterMailbox {
        await withCheckedContinuation { continuation in
            let mailbox = FilterMailbox(rate: rate)
            register(mailbox)
            queue.async { continuation.resume(returning: mailbox) }
        }
    }

    func register(_ mailbox: FilterMailbox) {
        queue.async {
            self.taps.add(mailbox)
            mailbox.offer(self.gains)
        }
    }
}

final class FilterBank {
    let setup: vDSP_biquad_Setup?
    let gain: Float
    private let delays: UnsafeMutablePointer<Float>
    private let width = 2 * Equalizer.bands.count + 2

    init(_ gains: [Double], rate: Double) {
        delays = .allocate(capacity: 2 * width)
        delays.initialize(repeating: 0, count: 2 * width)
        let coefficients = Biquad.cascade(gains, rate: rate)
        let enabled = gains.contains { abs($0) >= 0.25 }
        setup = enabled ? vDSP_biquad_CreateSetup(coefficients, vDSP_Length(Equalizer.bands.count)) : nil
        gain = setup == nil ? 1 : Float(pow(10, -Biquad.headroom(coefficients, rate: rate) / 20))
    }

    deinit {
        if let setup { vDSP_biquad_DestroySetup(setup) }
        delays.deallocate()
    }

    func render(_ samples: UnsafeMutablePointer<Float>, count: Int, channel: Int) {
        guard let setup else { return }
        var scale = gain
        vDSP_vsmul(samples, 1, &scale, samples, 1, vDSP_Length(count))
        vDSP_biquad(setup, delays + channel * width, samples, 1, samples, 1, vDSP_Length(count))
    }
}

/// The producer reclaims retired setups. The render thread only exchanges references.
final class FilterMailbox: @unchecked Sendable {
    let rate: Double
    private var lock = os_unfair_lock()
    private var pending: FilterBank?
    private var retired: FilterBank?

    init(rate: Double) { self.rate = rate }

    func offer(_ gains: [Double]) {
        let next = FilterBank(gains, rate: rate)
        os_unfair_lock_lock(&lock)
        retired = nil
        pending = next
        os_unfair_lock_unlock(&lock)
    }

    func take(replacing old: inout FilterBank?) -> FilterBank? {
        guard os_unfair_lock_trylock(&lock) else { return nil }
        defer { os_unfair_lock_unlock(&lock) }
        guard let next = pending else { return nil }
        retired = old
        old = nil
        pending = nil
        return next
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
    var initial: FilterMailbox?
    private var mailbox: FilterMailbox?
    private var bank: FilterBank?
    private var previous: FilterBank?
    private var ramp = 1
    private var remaining = 0
    private let scratch = UnsafeMutablePointer<Float>.allocate(capacity: 1024)
    var sampleStride = 0
    private var bassCoefficient: Float = 0
    private var leftBass: Float = 0
    private var rightBass: Float = 0

    init(meter: PlaybackAudioMeter) {
        self.meter = meter
        scratch.initialize(repeating: 0, count: 1024)
    }

    func resetMeter() {
        leftBass = 0
        rightBass = 0
        // The meter samples every fourth PCM frame. A one-pole low-pass emphasises kicks.
        bassCoefficient = Float(1 - exp(-2 * .pi * 145 * 4 / sampleRate))
    }

    deinit { scratch.deallocate() }

    func prepare(_ format: AudioStreamBasicDescription) {
        sampleRate = format.mSampleRate
        channels = Int(format.mChannelsPerFrame)
        let planar = format.mFormatFlags & kAudioFormatFlagIsNonInterleaved != 0
        let stride = planar ? 1 : channels
        supported = format.mFormatID == kAudioFormatLinearPCM
            && format.mFormatFlags & kAudioFormatFlagIsFloat != 0
            && format.mFormatFlags & kAudioFormatFlagIsBigEndian == 0
            && format.mBitsPerChannel == 32 && (1...2).contains(channels)
            && Int(format.mBytesPerFrame) == stride * MemoryLayout<Float>.size
            && (8_000...384_000).contains(sampleRate)
        sampleStride = supported ? stride : 0
        bank = nil
        previous = nil
        mailbox = nil
        guard supported else { return }
        resetMeter()
        ramp = max(1, Int(sampleRate * 0.015))
        remaining = 0
        if let initial, initial.rate == sampleRate {
            mailbox = initial
            bank = initial.take(replacing: &previous)
        } else {
            let slot = FilterMailbox(rate: sampleRate)
            mailbox = slot
            EQState.shared.register(slot)
        }
        initial = nil
    }

    func process(_ list: UnsafeMutablePointer<AudioBufferList>, frames: Int) {
        guard supported, frames > 0 else { return }
        let buffers = UnsafeMutableAudioBufferListPointer(list)
        guard buffers.count == (sampleStride > 1 ? 1 : channels) else { return }
        for i in 0..<buffers.count {
            let buffer = buffers[i]
            guard buffer.mData != nil, Int(buffer.mNumberChannels) == sampleStride,
                  frames <= Int(buffer.mDataByteSize) / (4 * sampleStride) else { return }
        }
        if remaining == 0, let next = mailbox?.take(replacing: &previous) {
            previous = bank
            bank = next
            remaining = ramp
        }
        guard let bank, bank.setup != nil || remaining > 0 else { return }
        var offset = 0
        while offset < frames {
            let count = min(512, frames - offset)
            for channel in 0..<channels {
                let buffer = buffers[sampleStride == 1 ? channel : 0]
                let data = buffer.mData!.assumingMemoryBound(to: Float.self)
                let start = offset * sampleStride + (sampleStride == 1 ? 0 : channel)
                let old = scratch + 512
                for i in 0..<count {
                    scratch[i] = data[start + i * sampleStride]
                    if remaining > 0 { old[i] = scratch[i] }
                }
                bank.render(scratch, count: count, channel: channel)
                if remaining > 0 { previous?.render(old, count: count, channel: channel) }
                for i in 0..<count {
                    var value = scratch[i]
                    if i < remaining {
                        value += (old[i] - value) * Float(remaining - i) / Float(ramp)
                    }
                    data[start + i * sampleStride] = value.isFinite ? value : 0
                }
            }
            remaining = max(0, remaining - count)
            offset += count
        }
    }

    func measure(_ list: UnsafeMutablePointer<AudioBufferList>, frames: Int) {
        guard sampleStride > 0, frames > 0 else { return }
        let now = CACurrentMediaTime()
        guard meter.isRequested(at: now) else { return }
        let buffers = UnsafeMutableAudioBufferListPointer(list)
        guard buffers.count == (sampleStride > 1 ? 1 : channels) else { return }
        let interleaved = sampleStride > 1
        let channelCount = min(2, interleaved ? sampleStride : buffers.count)
        var energy: Float = 0
        var bassEnergy: Float = 0
        var count = 0
        for channel in 0..<channelCount {
            let buffer = buffers[interleaved ? 0 : channel]
            guard Int(buffer.mNumberChannels) == sampleStride,
                  let samples = buffer.mData?.assumingMemoryBound(to: Float.self) else { continue }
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
    ctx.prepare(format.pointee)
}

private let tapUnprepare: MTAudioProcessingTapUnprepareCallback = { _ in }

private let tapProcess: MTAudioProcessingTapProcessCallback = { tap, frames, _, bufferList, framesOut, flagsOut in
    let status = MTAudioProcessingTapGetSourceAudio(tap, frames, bufferList, flagsOut, nil, framesOut)
    guard status == noErr else { framesOut.pointee = 0; return }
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

    static func cascade(_ gains: [Double], rate: Double) -> [Double] {
        Equalizer.bands.enumerated().flatMap { i, frequency in
            let kind: Kind = i == 0 ? .lowShelf : (i == Equalizer.bands.count - 1 ? .highShelf : .peak)
            return coefficients(kind, frequency: min(frequency, rate * 0.45), gainDB: gains[i],
                                q: 1, sampleRate: rate)
        }
    }

    // Log spacing resolves bass peaks. Linear spacing covers the upper shelf and Nyquist.
    static func headroom(_ c: [Double], rate: Double) -> Double {
        var peak = 1.0
        for i in 0...512 {
            let x = Double(i) / 512
            for w in [Double.pi * x, Double.pi * pow(20 / rate, 1 - x)] {
                let a = cos(w), b = sin(w)
                func power(_ p: Double, _ q: Double, _ r: Double) -> Double {
                    let real = (p + r) * a + q
                    let imag = (p - r) * b
                    return real * real + imag * imag
                }
                var product = 1.0
                for j in stride(from: 0, to: c.count, by: 5) {
                    product *= power(c[j], c[j+1], c[j+2]) / power(1, c[j+3], c[j+4])
                }
                peak = max(peak, product)
            }
        }
        return peak > 1.00001 ? 10 * log10(peak) + 0.05 : 0
    }

    /// Gain in dB of the whole cascade at `frequency` — for drawing the curve.
    static func response(gains: [Double], at frequency: Double, sampleRate: Double = 44_100) -> Double {
        var total = 0.0
        for (i, f0) in Equalizer.bands.enumerated() {
            let kind: Kind = i == 0 ? .lowShelf : (i == Equalizer.bands.count - 1 ? .highShelf : .peak)
            let c = coefficients(kind, frequency: min(f0, sampleRate * 0.45), gainDB: gains[i], q: 1, sampleRate: sampleRate)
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
