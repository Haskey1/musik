import AVFoundation
import SwiftUI

struct RecapAudioPlan: Equatable {
    let ids: [Int]
    let monthTrack: Int?
    let ending: Bool

    init(playlist: [Int], monthTrack: Int?, ending: Bool) {
        self.monthTrack = monthTrack
        self.ending = ending
        if let monthTrack {
            ids = [monthTrack] + Array(playlist.filter { $0 != monthTrack }.prefix(3))
        } else {
            ids = Array(playlist.prefix(4))
        }
    }

    func waitingForMonth(current: Int?, ready: Int?) -> Bool {
        guard let monthTrack else { return false }
        return current != monthTrack && ready != monthTrack
    }
}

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
    private var preparation: Task<Void, Never>?
    private var currentID: Int?
    private(set) var current: AVAudioPlayer?
    private var tail: AVAudioPlayer?
    private var position = 1.0
    static let transitionDuration = 2.45
    private var duration = RecapSoundtrack.transitionDuration
    private var gain: Float = 1
    private var planState = RecapAudioPlan(playlist: [], monthTrack: nil, ending: false)
    private var ending: Bool { planState.ending }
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

    func plan(_ plan: RecapAudioPlan, api: APIClient) {
        planState = plan
        requested = ending ? nil : plan.ids.first
        queue = plan.ids
        for id in Array(requests.keys) where !queue.contains(id) {
            requests.removeValue(forKey: id)?.cancel()
        }
        // A backward tap can put the visible month behind two speculative requests.
        if let id = plan.monthTrack, clips[id] == nil, requests[id] == nil,
           requests.count >= 2, let last = queue.last(where: { requests[$0] != nil }) {
            requests.removeValue(forKey: last)?.cancel()
        }
        pump(api)
    }

    private func pump(_ api: APIClient) {
        for id in queue where requests.count < 2 && clips[id] == nil && requests[id] == nil {
            let session = generation
            requests[id] = Task { [weak self] in
                var response: Response?
                for attempt in 0...1 {
                    if attempt > 0 {
                        guard self?.planState.monthTrack == id else { break }
                        do { try await Task.sleep(nanoseconds: 300_000_000) } catch { return }
                    }
                    guard !Task.isCancelled else { return }
                    response = try? await api.get("/api/year-recap/clips/\(id)",
                        query: [URLQueryItem(name: "mix", value: "1")], timeout: 42)
                    if response?.audio.isEmpty == false { break }
                }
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
                    if self.planState.monthTrack == nil, self.current == nil, self.requested == id { self.requested = self.queue.first ?? self.clips.keys.sorted().first }
                    self.pump(api)
                }
            }
        }
    }

    func update(paused: Bool, muted: Bool) {
        self.muted = muted
        guard suspended != paused else { return }
        suspended = paused
        lastTick = ProcessInfo.processInfo.systemUptime
        for deck in [current, tail].compactMap({ $0 }) {
            if paused { deck.pause() } else { deck.play() }
        }
    }

    private var readyID: Int? {
        guard let requested, clips[requested] != nil else { return nil }
        return requested
    }

    private func start(_ id: Int, fade: Double) {
        guard preparation == nil, let data = clips[id]?.data else { return }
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
            guard !self.ending, !self.suspended, (self.readyID ?? self.currentID) == id else { return }
            guard let prepared, prepared.play() else {
                self.requested = nil
                self.clips[id] = nil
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
        let waiting = planState.waitingForMonth(current: currentID, ready: readyID)
        let target: Float = muted || ending || waiting ? 0 : 1
        let step = Float(dt / (ending && !muted ? 4 : 0.18))
        gain += max(-step, min(step, target - gain))
        if (ending || waiting) && gain == 0 { clearDecks(); return }

        // If another swipe arrives mid-transition, finish the active blend
        // before reusing its quieter deck. Only the latest selection starts.
        let ready = requested.map { $0 != currentID && clips[$0] != nil } ?? false
        if position >= 1 && !ending && !waiting {
            if ready, let id = requested {
                let left = current.map { $0.duration - $0.currentTime } ?? 1.3
                let blend = min(Self.transitionDuration, max(0.18, left - 0.08))
                let fade = current == nil ? 1.2 : blend
                start(id, fade: planState.monthTrack == nil ? fade : min(0.45, fade))
            } else if let deck = current, let id = currentID {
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
        position = 1
    }

    func stop() {
        generation += 1
        requests.values.forEach { $0.cancel() }
        requests.removeAll()
        clips.removeAll()
        queue.removeAll()
        requested = nil
        clearDecks()
    }
}
