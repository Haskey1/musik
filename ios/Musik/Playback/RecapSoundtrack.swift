import AVFoundation
import SwiftUI

/// A session lives only as long as the recap. The page clock never seeks a deck.
@MainActor
final class RecapSoundtrack: ObservableObject {
    private struct Response: Decodable { let audio: Data }
    private struct Clip {
        let data: Data
        var envelope: RecapLightEnvelope?
    }

    private var clips: [Int: Clip] = [:]
    private var requests: [Int: Task<Void, Never>] = [:]
    private var queue: [Int] = []
    private var requested: Int?
    private var candidates: [Int] = []
    private var failed: Set<Int> = []
    private let audioID = UUID()
    @Published private(set) var audible = false

    nonisolated static func candidate(_ ids: [Int], excluding failed: Set<Int>) -> Int? {
        ids.prefix(4).first { !failed.contains($0) }
    }

    private func reject(_ id: Int) {
        failed.insert(id)
        clips[id] = nil
        guard requested == id || currentID == id else { return }
        if requested == id { requested = Self.candidate(candidates, excluding: failed) }
        if requested == nil || currentID == id || (currentID != nil && currentID != requested) {
            clearDecks()
        }
    }
    private var preparation: Task<Void, Never>?
    private var currentID: Int?
    private(set) var current: AVAudioPlayer?
    private var tail: AVAudioPlayer?
    private var position = 1.0
    static let transitionDuration = 2.45
    private var duration = RecapSoundtrack.transitionDuration
    private var gain: Float = 1
    private var ending = false
    private var waitingForClip = 0.0
    private var suspended = false
    private var muted = false
    private var generation = 0
    private var lastTick = ProcessInfo.processInfo.systemUptime
    var envelope: RecapLightEnvelope? { currentID.flatMap { clips[$0]?.envelope } }

    static func levels(_ progress: Double) -> (incoming: Float, outgoing: Float) {
        // Keep full power, but spend less time with both vocals in front.
        let x = max(0, min(1, progress))
        let angle = (0.5 * x + 0.5 * x * x * (3 - 2 * x)) * .pi / 2
        return (Float(sin(angle)), Float(cos(angle)))
    }

    func plan(_ ids: [Int], ending: Bool, api: APIClient) {
        self.ending = ending
        waitingForClip = 0
        preparation?.cancel()
        preparation = nil
        candidates = Array(ids.prefix(4))
        requested = ending ? nil : Self.candidate(candidates, excluding: failed)
        queue = candidates.filter { !failed.contains($0) }
        if !ending && requested == nil { clearDecks() }
        if current == nil { AudioSessionUse.release(audioID) }
        for id in Array(requests.keys) where !queue.contains(id) {
            requests.removeValue(forKey: id)?.cancel()
        }
        pump(api)
    }

    private func pump(_ api: APIClient) {
        for id in queue where requests.count < 2 && clips[id] == nil && requests[id] == nil {
            let session = generation
            requests[id] = Task { [weak self] in
                let response: Response? = try? await api.get("/api/year-recap/clips/\(id)",
                    query: [URLQueryItem(name: "mix", value: "1")], timeout: 42)
                guard !Task.isCancelled, let self, self.generation == session else { return }
                self.requests[id] = nil
                self.queue.removeAll { $0 == id }
                if let data = response?.audio, !data.isEmpty {
                    self.clips[id] = Clip(data: data, envelope: nil)
                    self.pump(api)
                    let envelope = await Task.detached(priority: .utility) {
                        RecapLightEnvelope.decode(mp3: data)
                    }.value
                    if self.generation == session { self.clips[id]?.envelope = envelope }
                } else {
                    self.reject(id)
                    self.pump(api)
                }
            }
        }
    }

    func update(paused: Bool, muted: Bool) {
        self.muted = muted
        guard suspended != paused else { return }
        suspended = paused
        if paused { audible = false }
        else if current != nil { AudioSessionUse.acquire(audioID) }
        lastTick = ProcessInfo.processInfo.systemUptime
        for deck in [current, tail].compactMap({ $0 }) {
            if paused { deck.pause() } else { deck.play() }
        }
        if paused { AudioSessionUse.release(audioID) }
    }

    private var readyID: Int? {
        guard let requested, clips[requested] != nil else { return nil }
        return requested
    }

    private func start(_ id: Int, fade: Double) {
        guard preparation == nil, let data = clips[id]?.data else { return }
        AudioSessionUse.acquire(audioID)
        // Only one pending deck. Keep the current loop playing while the decoder warms up.
        preparation = Task { [weak self] in
            let prepared = await Task.detached(priority: .userInitiated) { () -> AVAudioPlayer? in
                guard let player = try? AVAudioPlayer(data: data), player.duration > 0.5 else { return nil }
                player.volume = 0
                player.numberOfLoops = -1
                return player.prepareToPlay() ? player : nil
            }.value
            guard let self, !Task.isCancelled else { return }
            self.preparation = nil
            guard !self.ending, !self.suspended, self.readyID == id else { return }
            guard let prepared, prepared.play() else {
                self.reject(id)
                return
            }
            self.activate(prepared, id: id, fade: fade)
        }
    }

    private func activate(_ next: AVAudioPlayer, id: Int, fade: Double) {
        tail = current
        current = next
        currentID = id
        duration = min(fade, next.duration * 0.32)
        position = 0
    }

    func tick() {
        let now = ProcessInfo.processInfo.systemUptime
        let dt = min(0.1, now - lastTick)
        lastTick = now
        guard !suspended else { return }
        if let id = currentID, current?.isPlaying == false, !ending { reject(id) }
        let sounding = !muted && (current?.isPlaying == true || tail?.isPlaying == true)
        if audible != sounding { audible = sounding }
        // Keep the intended overlap but don't loop an unrelated slide indefinitely.
        if currentID != nil && requested != currentID && !ending {
            waitingForClip += dt
        } else {
            waitingForClip = 0
        }
        let expired = waitingForClip >= Self.transitionDuration
        let target: Float = muted || ending || expired ? 0 : 1
        let step = Float(dt / (ending && !muted ? 4 : 0.18))
        gain += max(-step, min(step, target - gain))
        if ending && gain == 0 { clearDecks(); return }
        if expired && gain == 0 {
            current?.stop()
            tail?.stop()
            current = nil
            tail = nil
            currentID = nil
            position = 1
            if preparation == nil { AudioSessionUse.release(audioID) }
        }

        // If another swipe arrives mid-transition, finish the active blend
        // before reusing its quieter deck. Only the latest selection starts.
        let ready = requested.map { $0 != currentID && clips[$0] != nil } ?? false
        if position >= 1 && !ending {
            if ready, let id = requested {
                let left = current.map { $0.duration - $0.currentTime } ?? 1.3
                let blend = min(Self.transitionDuration, max(0.18, left - 0.08))
                start(id, fade: current == nil ? 1.2 : blend)
            } else if let deck = current, let id = currentID, requested == id {
                let left = deck.duration - deck.currentTime
                if left <= min(3.2, deck.duration * 0.32) {
                    start(id, fade: max(0.1, left - 0.08))
                }
            }
        }
        let rush = ready && requested != currentID
        position = min(1, position + dt / (rush ? min(duration, 0.35) : duration))
        let mix = Self.levels(position)
        current?.volume = gain * mix.incoming
        tail?.volume = gain * mix.outgoing
        if position >= 1 { tail?.stop(); tail = nil }
    }

    private func clearDecks() {
        preparation?.cancel()
        preparation = nil
        current?.stop()
        tail?.stop()
        current = nil
        tail = nil
        currentID = nil
        audible = false
        AudioSessionUse.release(audioID)
        position = 1
    }

    func stop() {
        generation += 1
        requests.values.forEach { $0.cancel() }
        requests.removeAll()
        clips.removeAll()
        queue.removeAll()
        failed.removeAll()
        candidates.removeAll()
        requested = nil
        clearDecks()
    }
}
