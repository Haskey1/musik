import AVFoundation
import Foundation

/// Light levels keyed to playback time, computed once from the decoded recap clip.
struct RecapLightEnvelope: Sendable {
    private let frames: [PlaybackAudioLevels]
    private let interval: TimeInterval

    static func decode(mp3: Data) -> Self? {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mp3")
        defer { try? FileManager.default.removeItem(at: url) }
        do {
            try mp3.write(to: url)
            return try Self(reading: url)
        } catch {
            return nil
        }
    }

    init?(reading url: URL) throws {
        let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
        let format = file.processingFormat
        let sampleRate = format.sampleRate
        guard sampleRate.isFinite, sampleRate >= 8_000, sampleRate <= 192_000,
              file.length > 0, format.channelCount > 0 else { return nil }
        // The server previews are 16 seconds. Keep the buffer bounded even with older servers.
        let capacity = AVAudioFrameCount(min(file.length, AVAudioFramePosition(sampleRate * 24)))
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return nil }
        try file.read(into: buffer)
        guard let pcm = buffer.floatChannelData, buffer.frameLength > 0 else { return nil }

        let window = Int(sampleRate / 30)
        interval = Double(window) / sampleRate
        let channelCount = min(Int(format.channelCount), 2)
        let frameCount = Int(buffer.frameLength)
        let decimation = 4
        let coefficient = Float(1 - exp(-2 * .pi * 145 * Double(decimation) / sampleRate))
        var lowPass = [Float](repeating: 0, count: channelCount)
        var loudness: [Float] = []
        var bass: [Float] = []
        for start in stride(from: 0, to: frameCount, by: window) {
            var total: Float = 0
            var filtered: Float = 0
            var count = 0
            let end = min(start + window, frameCount)
            for channel in 0..<channelCount {
                var low = lowPass[channel]
                let samples = pcm[channel]
                for i in stride(from: start, to: end, by: decimation) {
                    let sample = samples[i]
                    low += (sample - low) * coefficient
                    total += sample * sample
                    filtered += low * low
                    count += 1
                }
                lowPass[channel] = low.isFinite ? low : 0
            }
            loudness.append(total.isFinite ? sqrt(total / Float(count)) : 0)
            bass.append(filtered.isFinite ? sqrt(filtered / Float(count)) : 0)
        }

        // Normalize each band to the clip itself, so quiet tracks still move the light
        // and heavily mastered tracks retain visible accents rather than sitting at full glow.
        let normalizedLoudness = Self.normalize(loudness)
        let normalizedBass = Self.normalize(bass)
        var smoothed = PlaybackAudioLevels()
        let step = Float(interval)
        frames = zip(normalizedLoudness, normalizedBass).map { level, bass in
            smoothed = smoothed.easing(toward: PlaybackAudioLevels(level: level, bass: bass), elapsed: step)
            return smoothed
        }
    }

    func levels(at time: TimeInterval) -> PlaybackAudioLevels {
        guard time.isFinite, time >= 0, time < interval * Double(frames.count) else { return PlaybackAudioLevels() }
        let position = time / interval
        let index = min(Int(position), frames.count - 1)
        let current = frames[index]
        guard index + 1 < frames.count else { return current }
        let next = frames[index + 1]
        let fraction = Float(position - Double(index))
        return PlaybackAudioLevels(level: current.level + (next.level - current.level) * fraction,
                                   bass: current.bass + (next.bass - current.bass) * fraction)
    }

    private static func normalize(_ samples: [Float]) -> [Float] {
        let ordered = samples.sorted()
        let last = ordered.count - 1
        let ceiling = max(0.015, ordered[last * 9 / 10], ordered[last] * 0.36)
        let floor = min(ceiling * 0.77, ordered[last / 5] * 0.86)
        let range = max(0.012, ceiling - floor)
        return samples.map { min(max(($0 - floor) / range, 0), 1) }
    }
}
