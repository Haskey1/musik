import AVFoundation
import MediaPlayer
import Network
import UIKit

enum RadioAnchor {
    case track(Int)
    case artist(String)
    case album(String, artist: String?)

    var body: [String: Any] {
        switch self {
        case .track(let id): return ["seed_track_id": id]
        case .artist(let name): return ["seed_artist": name]
        case .album(let title, let artist):
            var fields: [String: Any] = ["seed_album": title]
            if let artist { fields["seed_artist"] = artist }
            return fields
        }
    }
}

enum QueueJump {
    static func body(session: String, track: Int, index: Int, fixed: Bool,
                     currentIndex: Int?, currentID: Int?) -> [String: Any]? {
        guard index >= 0 else { return nil }
        if fixed {
            guard index != currentIndex else { return nil }
            return ["session_id": session, "index": index]
        }
        guard track != currentID else { return nil }
        return ["session_id": session, "index": index, "track_id": track]
    }

    static func canJumpOffline(_ tracks: [Track], current: Int, index: Int, id: Int) -> Bool {
        tracks.indices.contains(index) && index != current && tracks[index].id == id
    }
}

enum RepeatAction {
    case advance, restartLocal, rewind, requestRepeat

    static func atEnd(enabled: Bool, fading: Bool, offline: Bool, online: Bool, supported: Bool,
                      returningToRadio: Bool = false) -> Self {
        guard enabled && !fading else { return .advance }
        if offline { return returningToRadio ? .advance : .restartLocal }
        return online && supported ? .requestRepeat : .rewind
    }
}

struct PlaybackFailures {
    private var lastGeneration: Int?
    private var count = 0

    func claimed(_ generation: Int) -> Bool { lastGeneration == generation }

    mutating func claim(_ generation: Int) -> Bool {
        guard lastGeneration != generation else { return false }
        lastGeneration = generation
        return true
    }

    mutating func shouldAdvance() -> Bool {
        count += 1
        return count <= 3
    }

    mutating func played() { count = 0 }
}

/// One logical listen, including stream reloads during failover.
@MainActor
final class PlaybackStartReport {
    let sessionID: String
    let impressionID: String?
    let occurrence: Int
    private let body: [String: Any]
    private(set) var acknowledged = false
    private(set) var inFlight: Task<Void, Never>?
    private var rejected = false

    init(sessionID: String, impressionID: String?, occurrence: Int, body: [String: Any]) {
        self.sessionID = sessionID
        self.impressionID = impressionID
        self.occurrence = occurrence
        self.body = body
    }

    func matches(sessionID: String?, impressionID: String?, occurrence: Int) -> Bool {
        self.sessionID == sessionID && self.impressionID == impressionID && self.occurrence == occurrence
    }

    @discardableResult
    func send(using send: @escaping @MainActor ([String: Any]) async throws -> EventResult) -> Task<Void, Never>? {
        if acknowledged || rejected { return nil }
        if let inFlight { return inFlight }
        let task = Task { [weak self] in
            guard let self else { return }
            defer { self.inFlight = nil }
            do {
                try Task.checkCancellation()
                let result = try await send(self.body)
                try Task.checkCancellation()
                if result.ignored == true {
                    self.rejected = true
                } else if result.sessionId == nil || result.sessionId == self.sessionID {
                    self.acknowledged = true
                }
            } catch {
                // Keep the original body and identifier for the next attempt.
            }
        }
        inFlight = task
        return task
    }

    func cancel() { inFlight?.cancel() }
}

/// Playback state machine mirroring the web client (app.js):
/// start → stream (+auth) → track_start → progress every ~4 s → track_end | skip → next.
/// Radio sessions have an endless `queue`; fixed lists (mixes, albums, `/api/play`)
/// carry `tracks` and stop with `ended: true` instead of falling back to radio.
@MainActor
final class PlayerController: ObservableObject {
    @Published private(set) var current: Track?
    // Keep starts visible while the server's profile index catches up.
    @Published private(set) var recentStarts = UserDefaults.standard.array(forKey: "recentStarts") as? [Int] ?? []
    @Published private(set) var queue: [QueueItem] = []
    @Published private(set) var playlist: [Track] = []
    @Published private(set) var fixed = false
    @Published private(set) var listName: String?
    @Published private(set) var radioMood: String?

    func clearRadioMood() {
        radioMood = nil
    }
    @Published private(set) var maturity: String?
    @Published private(set) var isPlaying = false
    @Published private(set) var isBuffering = false
    @Published private(set) var trackOccurrence = 0
    @Published private(set) var repeatTrack = false
    /// Position and duration change twice a second; they live in `clock` so that only the
    /// seek bar, the mini player's progress line and lyrics redraw — not every list row.
    let clock = PlaybackClock()
    private(set) var audioMeter = PlaybackAudioMeter()
    private(set) var position: Double = 0 {
        didSet { if clock.position != position { clock.position = position } }
    }
    private(set) var duration: Double = 0 {
        didSet { if clock.duration != duration { clock.duration = duration } }
    }
    @Published private(set) var disliked = false
    /// A start / skip request is in flight.
    @Published private(set) var busy = false
    /// Playing files from the phone (saved or prefetched) without the server.
    @Published private(set) var offlineMode = false
    /// The device has a network path (NWPathMonitor); says nothing about the server itself.
    @Published private(set) var networkUp = true

    weak var app: AppState?

    private let api: APIClient
    private let settings: Settings
    private let offline: OfflineStore
    /// The active player. During a crossfade `spare` holds the outgoing track; afterwards
    /// the two swap roles, so the next crossfade starts the other way round.
    private var player = AVPlayer()
    private var spare = AVPlayer()

    private(set) var sessionId: String?
    /// Bumped whenever the loaded item or pending advance changes; stale item callbacks compare against it.
    private var generation = 0
    /// Identifies the latest start / skip / advance request; only its response is applied
    /// and only it clears `busy` (loading the next item bumps `generation`, not this).
    private var requestSeq = 0
    private var advancingRequest: Int?
    private var pendingTrackEnd: Int?
    private var pendingFailure: (generation: Int, error: Error?)?
    private var hasStartedPlayback = false
    private var startReport: PlaybackStartReport?
    private var listened: Double = 0
    private var lastPos: Double = 0
    private var lastProgressAt = Date.distantPast
    private var failures = PlaybackFailures()
    private var seeking = false
    private var seekSeq = 0
    private var playingLocalFile = false

    private var timeObserver: Any?
    private weak var timeObserverOwner: AVPlayer?
    /// A crossfade into the next track was started; the next `load` consumes it.
    private var crossfadeArmed = false
    private(set) var crossfading = false
    private var fadeTask: Task<Void, Never>?
    private var statusObservation: NSKeyValueObservation?
    private var itemObservation: NSKeyValueObservation?
    private var itemNotifications: [NSObjectProtocol] = []
    private var artworkTask: Task<Void, Never>?
    private var nowPlayingArtwork: MPMediaItemArtwork?
    private var preparing: Task<Void, Never>?
    private var pendingItem: AVPlayerItem?
    private var loadedAt: TimeInterval = 0
    private var ratingPending = false
    private var streamBase = ""
    private var wantsPlayback = false
    private var pausedRequest: Int?
    private var interruptionGeneration: Int?
    private var routeObserver: NSObjectProtocol?
    private var remoteTargets: [(MPRemoteCommand, Any)] = []
    private(set) var routeEpoch = 0
    private var interruptionObserver: NSObjectProtocol?

    // Offline playback: a local list played without server events.
    private var localQueue = LocalPlaybackQueue()
    private var offlineList: [Track] { localQueue.tracks }
    private var offlineIndex: Int { localQueue.index }
    private var playlistPosition: Int?
    /// Entered automatically because the server went away (vs. «Сохранённые» chosen by hand);
    /// only then does the player switch back to online radio when the network returns.
    private var offlineFallback: Bool { localQueue.automatic }
    @Published private var networkWait = NetworkWait.none
    var showsPause: Bool { isPlaying || networkWait == .resume }
    private var probeTask: Task<Void, Never>?
    private var stallTask: Task<Void, Never>?
    private let pathMonitor = NWPathMonitor()

    init(api: APIClient, settings: Settings, offline: OfflineStore) {
        self.api = api
        self.settings = settings
        self.offline = offline
        player.automaticallyWaitsToMinimizeStalling = true
        spare.automaticallyWaitsToMinimizeStalling = true
        configureAudioSession()
        configureRemoteCommands()
        observePlayer()
        observeNetwork()
    }

    var hasSession: Bool { sessionId != nil }

    // MARK: - Starting playback

    func startRadio(seed: Int? = nil, mood: String? = nil) {
        startRadio(anchor: seed.map(RadioAnchor.track), mood: mood)
    }

    func startRadio(anchor: RadioAnchor?, mood: String? = nil) {
        var body = anchor?.body ?? [:]
        start {
            if let mood {
                let context = try await self.api.moodContext(named: mood)
                body["context_ids"] = [context.contextId]
                body["mood"] = Self.moodPresetKey(mood)
            }
            return try await self.api.post("/api/radio/start", body)
        }
    }

    private static func moodPresetKey(_ mood: String) -> String {
        switch mood.lowercased() {
        case "бодрое": return "energy"
        case "спокойное": return "calm"
        case "весёлое", "веселое": return "happy"
        case "грустное": return "sad"
        default: return mood.lowercased()
        }
    }

    /// POST /api/play: `track_id`, `track_ids`, `artist`, `album`, `start_track_id`, `name`.
    func play(_ body: [String: Any]) {
        start { try await self.api.post("/api/play", body) }
    }

    /// Plays an artist or an album as a fixed list of ids, like the web UI does.
    /// `/api/play` with `artist` only matches the exact artist field, so tracks where the
    /// artist is a co-author («X feat. Y») — which `/api/library` does list — weren't found.
    /// `tracks` is the list the page already shows; without it the library is asked first.
    func playCatalog(artist: String?, album: String? = nil, tracks: [Track] = [],
                     startTrackId: Int? = nil) {
        let artistName = artist?.trimmingCharacters(in: .whitespaces) ?? ""
        let albumName = album?.trimmingCharacters(in: .whitespaces) ?? ""
        let name = [artistName, albumName].filter { !$0.isEmpty }.joined(separator: " — ")
        start {
            var list = tracks
            if list.isEmpty {
                list = try await self.api.library(artist: artistName.isEmpty ? nil : artistName,
                                                  album: albumName.isEmpty ? nil : albumName)
            }
            guard !list.isEmpty else {
                throw APIError(status: 0, code: "empty", message: "Треков не нашлось")
            }
            var body: [String: Any] = ["track_ids": list.map(\.id), "name": name.isEmpty ? "Плейлист" : name]
            if let startTrackId { body["start_track_id"] = startTrackId }
            return try await self.api.post("/api/play", body)
        }
    }

    func playMix(_ kind: String, startTrackId: Int? = nil) {
        let escaped = kind.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? kind
        var body: [String: Any] = [:]
        if let startTrackId { body["start_track_id"] = startTrackId }
        start { try await self.api.post("/api/mixes/\(escaped)/play", body) }
    }

    func playSimilarNow() {
        guard let track = current else { return }
        start {
            let hits = try await self.api.recommendSeed(trackId: track.id)
            guard !hits.isEmpty else {
                throw APIError(status: 0, code: "empty", message: "Похожих треков не нашлось")
            }
            return try await self.api.post("/api/play", [
                "track_ids": hits.map(\.id),
                "name": "Похоже на «\(track.displayTitle)»",
            ])
        }
    }

    /// Jump inside the current list / radio queue.
    func jump(trackId: Int, index: Int) {
        if offlineMode {
            guard QueueJump.canJumpOffline(offlineList, current: offlineIndex, index: index, id: trackId),
                  offline.playableURL(trackId) != nil else { return }
            loadOffline(at: index)
            return
        }
        guard let sid = sessionId,
              let body = QueueJump.body(session: sid, track: trackId, index: index, fixed: fixed,
                                        currentIndex: playlistPosition, currentID: current?.id) else { return }
        start {
            try await self.api.post("/api/session/jump", body)
        }
    }

    private func start(_ request: @escaping () async throws -> PlayPayload) {
        crossfadeArmed = false
        let req = nextRequest()
        Task {
            defer { self.finish(req) }
            do {
                let payload = try await request()
                guard req == self.requestSeq else { return }
                self.apply(payload, autoplay: true)
            } catch {
                guard req == self.requestSeq else { return }
                // A failed online request must leave a playing local list intact.
                if Self.serverUnavailable(error), self.current == nil, !self.offline.saved.isEmpty {
                    self.enterOfflineFallback()
                } else {
                    self.app?.show(error)
                }
            }
        }
    }

    /// Resume the last session after an app restart (paused, like the web UI).
    func restore() async {
        guard current == nil, let sid = settings.sessionId else { return }
        do {
            let payload: PlayPayload = try await api.get("/api/now", query: [URLQueryItem(name: "session_id", value: sid)])
            // something else (a shared link) started playing while we were asking
            guard current == nil, requestSeq == 0 else { return }
            setSession(sid)
            apply(payload, autoplay: false)
        } catch let e as APIError where e.isNotFound {
            settings.sessionId = nil
        } catch {}
    }

    private func apply(_ p: PlayPayload, autoplay: Bool) {
        guard let cur = p.current else {
            if autoplay { app?.show("Здесь пока нечего играть") }
            return
        }
        leaveOffline()
        if let sid = p.sessionId { setSession(sid) }
        if let m = p.maturity { maturity = m }
        let tracks = p.tracks ?? []
        fixed = p.fixed ?? !tracks.isEmpty
        radioMood = p.personalRadio == true ? p.radioMood : nil
        playlistPosition = p.index
        if fixed {
            playlist = tracks
            queue = []
            listName = p.name.nonEmpty ?? p.mode
        } else {
            playlist = []
            queue = p.queue ?? []
            listName = p.name.nonEmpty ?? "Радио"
        }
        load(cur, autoplay: autoplay)
    }

    private func setSession(_ id: String) {
        if sessionId != id {
            startReport?.cancel()
            startReport = nil
        }
        sessionId = id
        settings.sessionId = id
    }

    // MARK: - Transport

    @discardableResult
    func userTogglePlayback() -> Bool {
        guard current != nil, wantsPlayback || networkWait == .resume || !busy else { return false }
        if !wantsPlayback, networkWait == .none, !networkUp, !playingLocalFile,
           pendingItem == nil, player.currentItem == nil { return false }
        togglePlay()
        Haptics.press()
        return true
    }

    @discardableResult
    func userNavigate(previous: Bool, requiresDestination: Bool = false) -> Bool {
        guard current != nil, !busy else { return false }
        let available = canNavigate(previous: previous)
        guard available || !requiresDestination else { return false }
        if previous { back() } else { skip() }
        if available { Haptics.tap() }
        return available
    }

    @discardableResult
    func userSeek(to seconds: Double) -> Bool {
        guard !busy, !seeking, current != nil, pendingItem == nil, duration > 0,
              seconds.isFinite, player.currentItem?.status == .readyToPlay else { return false }
        seek(to: seconds)
        Haptics.tap()
        return true
    }

    func togglePlay() {
        if showsPause || wantsPlayback {
            pause()
        } else {
            resume()
        }
    }

    func resume() {
        pausedRequest = nil
        if pendingItem != nil {
            wantsPlayback = true
            isPlaying = true
            isBuffering = true
            watchStall()
            updateNowPlaying()
            return
        }
        if networkWait != .none {
            networkWait = .resume
            if networkWait.shouldResume(ready: localQueue.canReturn(online: networkUp), busy: busy) {
                returnOnline()
            } else {
                app?.show("Воспроизведение продолжится, когда появится связь")
            }
            return
        }
        guard let track = current else { return }
        if player.currentItem == nil || player.currentItem?.status == .failed {
            if offlineMode, offline.playableURL(track.id) == nil {
                offlineStep(+1)
                return
            }
            load(track, autoplay: true, continuing: hasStartedPlayback)
            return
        }
        wantsPlayback = true
        activateAudioSession()
        player.play()
        sendStart(track)
    }

    func pause() {
        clock.isAdvancing = false
        networkWait.pause()
        interruptionGeneration = nil
        wantsPlayback = false
        if busy { pausedRequest = requestSeq }
        isPlaying = false
        isBuffering = false
        stallTask?.cancel()
        stopFadeNow()
        updateNowPlaying()
        player.pause()
    }

    func toggleRepeat() {
        repeatTrack.toggle()
    }

    func seek(to seconds: Double) {
        seek(to: seconds, playAfterSeeking: false)
    }

    private func seek(to seconds: Double, playAfterSeeking: Bool) {
        guard seconds.isFinite else { return }
        if pendingItem != nil {
            player.pause()
            position = max(0, duration > 0 ? min(seconds, duration - 0.25) : seconds)
            lastPos = position
            return
        }
        guard player.currentItem != nil else { return }
        stopFadeNow()
        let target = max(0, duration > 0 ? min(seconds, duration - 0.25) : seconds)
        seekSeq += 1
        let seekID = seekSeq
        seeking = true
        clock.isAdvancing = false
        position = target
        lastPos = target
        player.seek(to: CMTime(seconds: target, preferredTimescale: 600),
                    toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] finished in
            Task { @MainActor in
                guard let self, self.seekSeq == seekID else { return }
                self.seeking = false
                self.lastPos = self.player.currentTime().seconds
                self.updateClockAdvancement()
                if finished, playAfterSeeking, self.wantsPlayback { self.player.play() }
                self.updateNowPlaying()
            }
        }
    }

    /// «Другое»: skips the track and tells the server this kind of music is not wanted now,
    /// so it rebuilds the queue away from it. Radio only; the already downloaded next
    /// track belongs to the old mood, so the answer is waited for instead.
    func changeMood() {
        guard !offlineMode, !fixed else { return }
        skip(reason: "mood_shift")
    }

    func skip(reason: String = "skipped") {
        guard !busy else { return }
        crossfadeArmed = false
        stopFadeNow()
        if offlineMode {
            offlineStep(+1)
            return
        }
        finishTrack(event: "skip", reason: reason)
    }

    private func nextRequest() -> Int {
        requestSeq += 1
        busy = true
        return requestSeq
    }

    private func finish(_ req: Int) {
        guard req == requestSeq else { return }
        busy = false
        if let failure = pendingFailure {
            pendingFailure = nil
            if failure.generation == generation {
                pendingTrackEnd = nil
                playbackFailed(gen: generation, error: failure.error)
                return
            }
        }
        if networkWait.shouldResume(ready: localQueue.canReturn(online: networkUp), busy: busy) {
            pendingTrackEnd = nil
            returnOnline()
            return
        }
        if let gen = pendingTrackEnd {
            pendingTrackEnd = nil
            trackFinished(gen: gen)
        }
    }

    func back() {
        if offlineMode {
            if position > 3 || offlineIndex == 0 {
                seek(to: 0)
                if !isPlaying { resume() }
            } else {
                offlineStep(-1)
            }
            return
        }
        guard current != nil, let sid = sessionId else { return }
        if position > 3 {
            seek(to: 0)
            listened = 0
            if !isPlaying { resume() }
            return
        }
        start { try await self.api.post("/api/session/back", ["session_id": sid]) }
    }

    private func trackFinished(gen: Int) {
        guard gen == generation, let track = current, wantsPlayback, !seeking, !failures.claimed(gen) else { return }
        if busy {
            if advancingRequest != requestSeq { pendingTrackEnd = gen }
            return
        }
        switch RepeatAction.atEnd(enabled: repeatTrack, fading: crossfadeArmed, offline: offlineMode,
                                  online: networkUp, supported: track.playbackV2 == true,
                                  returningToRadio: localQueue.canReturn(online: networkUp)) {
        case .restartLocal:
            loadOffline(at: offlineIndex)
        case .rewind:
            // No new impression is available. Keep the existing server lifecycle.
            seek(to: 0, playAfterSeeking: true)
        case .requestRepeat:
            finishTrack(event: "track_end", reason: "repeat")
        case .advance:
            if offlineMode { offlineStep(+1) }
            else { finishTrack(event: "track_end", reason: "completed") }
        }
    }

    private func finishTrack(event: String, reason: String? = nil) {
        guard !busy, let track = current, let body = eventBody(event, track: track, reason: reason) else { return }
        if !networkUp {
            enterOfflineFallback()
            return
        }
        let report = activeStartReport
        let gen = generation
        let req = nextRequest()
        advancingRequest = req
        // While online, the outcome determines the server's next track and impression.
        // If a cached track is ready, spend less time waiting before falling back to it.
        let cachedNext = upcomingTracks(1).first.map { offline.playableURL($0.id) != nil } ?? false
        let timeout: TimeInterval = cachedNext ? 3 : Self.eventTimeout
        if event == "skip" || event == "playback_error" {
            if pendingItem != nil {
                cancelPreparation()
                player.replaceCurrentItem(with: nil)
            }
            player.pause()
        }
        Task {
            defer {
                if self.advancingRequest == req { self.advancingRequest = nil }
                if req == self.requestSeq { self.crossfadeArmed = false }
                self.finish(req)
            }
            do {
                await report?.inFlight?.value
                guard req == self.requestSeq, gen == self.generation else { return }
                if let report, report === self.activeStartReport, !report.acknowledged {
                    await self.sendStartReport(report, timeout: timeout)?.value
                }
                guard req == self.requestSeq, gen == self.generation else { return }
                let res = try await self.sendEvent(body, retry: true, timeout: timeout)
                guard req == self.requestSeq, gen == self.generation else { return }
                if res.ignored == true, res.next?.impressionId == track.impressionId,
                   track.impressionId != nil {
                    // A retry after the last row must not reopen an already closed item.
                    self.pause()
                    return
                }
                self.advance(with: res)
            } catch {
                guard req == self.requestSeq, gen == self.generation else { return }
                if Self.serverUnavailable(error) {
                    self.enterOfflineFallback()
                } else {
                    self.app?.show(error)
                    if event == "skip", self.wantsPlayback { self.resume() }
                }
            }
        }
    }

    /// How long to wait for the server before playing from the phone instead.
    private static let eventTimeout: TimeInterval = 7

    private func advance(with res: EventResult) {
        applyLists(res)
        if let next = res.next {
            load(next, autoplay: true)
        } else if res.ended == true {
            pause()
            app?.show("Конец плейлиста")
        }
    }

    private func applyLists(_ res: EventResult) {
        if let sid = res.sessionId { setSession(sid) }
        if let m = res.maturity { maturity = m }
        if res.personalRadio != nil || res.next != nil {
            radioMood = res.personalRadio == true ? res.radioMood : nil
        }
        if let name = res.name.nonEmpty { listName = name }
        if let tracks = res.tracks {
            fixed = true
            playlist = tracks
            playlistPosition = res.index
        } else if let q = res.queue {
            let playingID = res.next?.id ?? current?.id
            queue = q.filter { $0.trackId != playingID }
        }
    }

    // MARK: - Rating

    var isFavorite: Bool {
        guard let id = current?.id else { return false }
        return app?.favoriteTracks.contains(id) ?? false
    }

    /// ♥ = favorite toggle; a fresh heart also sends a `like` event (as the web UI does).
    @discardableResult
    func like(onResult: ((Bool?) -> Void)? = nil) -> Bool {
        guard let track = current, let app, !ratingPending else { return false }
        ratingPending = true
        let gen = generation
        Task {
            defer { self.ratingPending = false }
            let liked = await app.toggleFavoriteTrack(track.id, track: track)
            onResult?(liked)
            self.updateFeedbackCommands()
            if liked == true, gen == self.generation,
               let res = try? await self.postEvent("like", track: track), gen == self.generation, !self.busy {
                self.applyLists(res)
                self.schedulePrefetch()
            }
        }
        return true
    }

    /// From the lock screen or the car: a dislike also moves on to the next track.
    func dislikeAndSkip() {
        guard let track = current, !busy else { return }
        if offlineMode {
            skip()
            return
        }
        let gen = generation
        let req = requestSeq
        guard !ratingPending else { return }
        ratingPending = true
        Task {
            defer { self.ratingPending = false }
            let res = try? await self.postEvent("dislike", track: track)
            guard gen == self.generation, req == self.requestSeq else { return }
            if let res {
                self.applyLists(res)
                self.app?.show("Дизлайк — меньше такого")
            }
            self.skip()
        }
    }

    func dislike() {
        guard let track = current else { return }
        let gen = generation
        let req = requestSeq
        Task {
            do {
                guard let res = try await self.postEvent("dislike", track: track),
                      gen == self.generation, req == self.requestSeq, !self.busy else { return }
                self.applyLists(res)
                self.schedulePrefetch()
                self.disliked = true
                self.updateFeedbackCommands()
                self.app?.show(res.ignored == true ? "Уже дизлайк" : "Дизлайк — меньше такого")
            } catch {
                self.app?.show(error)
            }
        }
    }

    /// Taps the dislike again: takes it back (history, counters and taste on the server).
    /// A server without the `undislike` event still gets the button reset, with a hint.
    func undislike() {
        guard let track = current, disliked else { return }
        let gen = generation
        let req = requestSeq
        Task {
            var note = "Дизлайк снят"
            do {
                if let res = try await self.postEvent("undislike", track: track),
                   gen == self.generation, req == self.requestSeq, !self.busy {
                    self.applyLists(res)
                    self.schedulePrefetch()
                }
            } catch let e as APIError where e.code == "unknown_event" {
                note = "Дизлайк снят в приложении — обнови сервер, чтобы он забыл его"
            } catch {
                self.app?.show(error)
                return
            }
            if gen == self.generation, req == self.requestSeq {
                self.disliked = false
                self.updateFeedbackCommands()
            }
            self.app?.show(note)
        }
    }

    // MARK: - Hiding

    enum HideTarget { case track, artist }

    /// «Скрыть»: never again in radio, mixes and recommendations (undo in Profile → Скрыто).
    func hide(_ target: HideTarget, track: Track? = nil) {
        guard let track = track ?? current else { return }
        let isCurrent = track.id == current?.id
        let gen = generation
        let req = requestSeq
        Task {
            do {
                let res = try await self.api.createRule(target: target == .artist ? "artist" : "track",
                                                        action: "block", track: track, sessionId: self.sessionId)
                self.app?.show(target == .artist ? "Артист «\(track.displayArtist)» скрыт" : "Трек скрыт")
                guard gen == self.generation, req == self.requestSeq, !self.busy else { return }
                if isCurrent {
                    self.skip()
                } else if !self.fixed, let q = res.playback?.queue {
                    self.queue = q
                    self.schedulePrefetch()
                }
            } catch {
                self.app?.show(error)
            }
        }
    }

    // MARK: - Loading

    private func load(_ track: Track, autoplay: Bool, continuing: Bool = false) {
        let local = offline.playableURL(track.id)
        let item: AVPlayerItem
        if let local {
            item = AVPlayerItem(url: local)
        } else {
            guard !offlineMode, let url = api.streamURL(for: track) else { return }
            guard let stream = try? api.mediaItem(for: url) else { return }
            streamBase = settings.baseURL
            item = stream
        }
        cancelPreparation()
        wantsPlayback = autoplay && pausedRequest != requestSeq
        let fadeLength = armedFadeLength(autoplay: wantsPlayback)
        crossfadeArmed = false
        if fadeLength == nil { stopFadeNow() }
        stallTask?.cancel()
        clock.isAdvancing = false
        generation += 1
        seekSeq += 1
        seeking = false
        playingLocalFile = local != nil
        let gen = generation
        let meter = PlaybackAudioMeter()
        audioMeter = meter
        current = track
        if !continuing {
            trackOccurrence += 1
            routeEpoch += 1
            loadedAt = ProcessInfo.processInfo.systemUptime
        }
        let resumeAt = continuing ? position : 0
        if !continuing {
            disliked = false
            hasStartedPlayback = false
            startReport?.cancel()
            startReport = nil
            listened = 0
        }
        position = resumeAt
        duration = track.duration ?? (continuing ? duration : 0)
        lastPos = resumeAt
        lastProgressAt = Date()

        if fadeLength == nil {
            player.pause()
            player.replaceCurrentItem(with: nil)
        }
        pendingItem = item
        isBuffering = wantsPlayback
        isPlaying = wantsPlayback
        if wantsPlayback { watchStall() }
        schedulePrefetch()
        nowPlayingArtwork = nil
        updateNowPlaying()
        loadNowPlayingArtwork(for: track)
        preparing = Task { [weak self] in
            await Equalizer.attach(to: item, meter: meter)
            guard !Task.isCancelled, let self, self.generation == gen, self.pendingItem === item else { return }
            self.pendingItem = nil
            self.stallTask?.cancel()
            self.preparing = nil
            self.observe(item, gen: gen)
            if let fadeLength, self.wantsPlayback, self.player.timeControlStatus == .playing {
                self.startCrossfade(into: item, length: fadeLength)
            } else {
                self.player.replaceCurrentItem(with: item)
            }
            if self.position > 0 { self.seek(to: self.position) }
            self.isBuffering = false
            if self.wantsPlayback {
                self.activateAudioSession()
                self.player.play()
                self.sendStart(track)
            } else {
                self.player.pause()
            }
        }
    }

    private func cancelPreparation() {
        preparing?.cancel()
        preparing = nil
        (pendingItem as? MediaItem)?.stream.invalidate()
        pendingItem?.asset.cancelLoading()
        pendingItem = nil
    }

    private func sendStart(_ track: Track) {
        hasStartedPlayback = true
        if activeStartReport == nil, let sessionId, let body = eventBody("track_start", track: track) {
            startReport?.cancel()
            startReport = PlaybackStartReport(sessionID: sessionId, impressionID: track.impressionId,
                                              occurrence: trackOccurrence, body: body)
        }
        if let report = activeStartReport {
            _ = sendStartReport(report, timeout: Self.eventTimeout)
        }
    }

    private var activeStartReport: PlaybackStartReport? {
        guard !offlineMode, let track = current, let report = startReport,
              report.matches(sessionID: sessionId, impressionID: track.impressionId,
                             occurrence: trackOccurrence) else { return nil }
        return report
    }

    private func sendStartReport(_ report: PlaybackStartReport, timeout: TimeInterval) -> Task<Void, Never>? {
        guard networkUp else { return nil }
        return report.send { [weak self] body in
            guard let self else { throw CancellationError() }
            return try await self.sendEvent(body, retry: true, timeout: timeout)
        }
    }

    private func observe(_ item: AVPlayerItem, gen: Int) {
        itemNotifications.forEach { NotificationCenter.default.removeObserver($0) }
        itemNotifications = [
            NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.trackFinished(gen: gen) }
            },
            NotificationCenter.default.addObserver(forName: .AVPlayerItemFailedToPlayToEndTime, object: item, queue: .main) { [weak self] note in
                let error = note.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error
                Task { @MainActor in self?.playbackFailed(gen: gen, error: error) }
            },
        ]
        itemObservation = item.observe(\.status, options: [.initial, .new]) { [weak self] item, _ in
            let status = item.status
            let error = item.error
            Task { @MainActor in
                guard let self, gen == self.generation, self.player.currentItem === item else { return }
                switch status {
                case .readyToPlay:
                    let d = item.duration.seconds
                    if d.isFinite, d > 0 { self.duration = d }
                    self.updateNowPlaying()
                case .failed:
                    self.playbackFailed(gen: gen, error: error)
                default:
                    break
                }
            }
        }
    }

    private func playbackFailed(gen: Int, error: Error?) {
        guard gen == generation, let track = current else { return }
        if busy {
            if advancingRequest != requestSeq { pendingFailure = (gen, error) }
            return
        }
        guard failures.claim(gen) else { return }
        guard wantsPlayback else { return }
        let recovery = streamFailure(error).recovery(local: offlineMode || playingLocalFile, online: networkUp) {
            api.switchToFallback(after: streamBase)
        }
        switch recovery {
        case .stop:
            pause()
            app?.show("Сервер отклонил запрос аудио")
            return
        case .retryFallback:
            app?.show("Основной сервер недоступен — переключаюсь на резервный")
            load(track, autoplay: true, continuing: true)
            return
        case .offline:
            enterOfflineFallback()
            return
        case .advance:
            break
        }
        app?.show("Не удалось воспроизвести «\(track.displayTitle)»")
        // Unsupported codec or a missing file: move on, but don't spin through a broken library.
        player.pause()
        crossfadeArmed = false
        stopFadeNow()
        guard failures.shouldAdvance() else { pause(); return }
        if offlineMode {
            offlineStep(+1)
        } else if track.playbackV2 == true {
            finishTrack(event: "playback_error")
        } else if fixed, let pos = playlistPosition,
                  let next = playlist.first(where: { ($0.position ?? -1) > pos }),
                  let index = next.position {
            jump(trackId: next.id, index: index)
        } else if !fixed, let next = queue.first {
            jump(trackId: next.trackId, index: 0)
        }
    }

    private func observePlayer() {
        attachObservers(to: player)
        let center = NotificationCenter.default
        interruptionObserver = center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            guard let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
            let options = AVAudioSession.InterruptionOptions(rawValue: note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0)
            MainActor.assumeIsolated {
                guard let self else { return }
                if type == .began {
                    let resume = self.wantsPlayback || self.interruptionGeneration != nil
                    self.pause()
                    self.interruptionGeneration = resume ? self.generation : nil
                    self.silenceAuxiliary()
                } else {
                    let resume = self.interruptionGeneration == self.generation
                    self.interruptionGeneration = nil
                    if resume && options.contains(.shouldResume) { self.resume() }
                }
            }
        }
        routeObserver = center.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] note in
            guard let raw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
                  let reason = AVAudioSession.RouteChangeReason(rawValue: raw) else { return }
            let previous = note.userInfo?[AVAudioSessionRouteChangePreviousRouteKey] as? AVAudioSessionRouteDescription
            MainActor.assumeIsolated {
                guard let self, AudioSessionUse.shouldPause(reason: reason, previous: previous?.outputs.map(\.portType) ?? [],
                    current: AVAudioSession.sharedInstance().currentRoute.outputs.map(\.portType)) else { return }
                self.pause()
                self.silenceAuxiliary()
            }
        }
    }

    private func silenceAuxiliary() {
        routeEpoch += 1
        NotificationCenter.default.post(name: AudioSessionUse.silence, object: nil)
    }

    private func updateClockAdvancement() {
        clock.isAdvancing = PlaybackClock.shouldAdvance(status: player.timeControlStatus, seeking: seeking)
    }

    private func attachObservers(to p: AVPlayer) {
        timeObserver = p.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.5, preferredTimescale: 600), queue: .main) { [weak self, weak p] time in
            let seconds = time.seconds
            let item = p?.currentItem
            Task { @MainActor in
                guard let self, self.pendingItem == nil, item != nil, self.player === p, self.player.currentItem === item else { return }
                self.tick(seconds)
            }
        }
        timeObserverOwner = p
        statusObservation = p.observe(\.timeControlStatus, options: [.initial, .new]) { [weak self] player, _ in
            let status = player.timeControlStatus
            Task { @MainActor in
                guard let self, self.pendingItem == nil, self.player === player, player.timeControlStatus == status else { return }
                let playing = status != .paused
                self.updateClockAdvancement()
                if status == .playing, let id = self.current?.id, !self.recentStarts.contains(id) {
                    self.recentStarts = Array(self.recentStarts.suffix(2047)) + [id]
                    UserDefaults.standard.set(self.recentStarts, forKey: "recentStarts")
                }
                self.isBuffering = status == .waitingToPlayAtSpecifiedRate
                if self.isBuffering { self.watchStall() } else { self.stallTask?.cancel() }
                if playing != self.isPlaying {
                    self.isPlaying = playing
                    self.updateNowPlaying()
                }
            }
        }
    }

    private func detachObservers() {
        if let t = timeObserver { timeObserverOwner?.removeTimeObserver(t) }
        timeObserver = nil
        timeObserverOwner = nil
        statusObservation = nil
    }

    // MARK: - Crossfade

    /// Near the end of a track, start the transition early: the usual «track finished»
    /// flow runs now, and `load` turns its start of the next track into a crossfade.
    private func maybeStartCrossfade() {
        guard !repeatTrack, settings.crossfadeEnabled, settings.crossfadeSeconds > 0,
              !crossfadeArmed, !crossfading, !busy, !seeking, isPlaying,
              let track = current, duration > 0 else { return }
        let fade = Double(settings.crossfadeSeconds)
        let left = duration - position
        // a short track (or a short tail) is left alone; the fade is at most a quarter of it
        guard duration >= fade * 4, left <= fade + 0.5, left > 1 else { return }
        guard let next = upcomingTracks(1).first else { return }
        if settings.crossfadeKeepAlbums, Self.sameAlbum(track, next) { return }
        crossfadeArmed = true
        trackFinished(gen: generation)
    }

    private static func sameAlbum(_ a: Track, _ b: Track) -> Bool {
        guard let x = a.album.nonEmpty, let y = b.album.nonEmpty else { return false }
        return x.caseInsensitiveCompare(y) == .orderedSame
            && (a.artist.nonEmpty ?? "").caseInsensitiveCompare(b.artist.nonEmpty ?? "") == .orderedSame
    }

    /// Length of the overlap if the next track should fade in over the one still playing.
    private func armedFadeLength(autoplay: Bool) -> Double? {
        guard crossfadeArmed, autoplay, !crossfading, isPlaying, let item = player.currentItem else { return nil }
        let total = item.duration.seconds
        let at = player.currentTime().seconds
        guard total.isFinite, at.isFinite, total - at > 0.8 else { return nil }
        return min(Double(settings.crossfadeSeconds), total - at)
    }

    /// The new item starts silent on the spare player, which then becomes the active one;
    /// the old player keeps playing its tail and fades out.
    private func startCrossfade(into item: AVPlayerItem, length: Double) {
        let outgoing = player
        let incoming = spare
        incoming.volume = 0
        incoming.replaceCurrentItem(with: item)
        incoming.play()
        detachObservers()
        spare = outgoing
        player = incoming
        attachObservers(to: incoming)
        crossfading = true
        fadeTask = Task { @MainActor [weak self] in
            await self?.runFade(out: outgoing, into: incoming, length: length)
        }
    }

    /// Equal-power curves. The outgoing track keeps full volume until the new one is
    /// really playing, so a slow stream gives a plain cut, not silence.
    nonisolated static func fadeVolumes(_ fraction: Double) -> (out: Float, incoming: Float) {
        let t = min(1, max(0, fraction))
        return (Float(cos(t * .pi / 2)), Float(sin(t * .pi / 2)))
    }

    private func runFade(out: AVPlayer, into incoming: AVPlayer, length: Double) async {
        var waited = 0.0
        while incoming.timeControlStatus != .playing, waited < 4 {
            try? await Task.sleep(nanoseconds: 50_000_000)
            waited += 0.05
            if Task.isCancelled { return }
        }
        guard incoming.timeControlStatus == .playing else { stopFadeNow(); return }
        let started = ProcessInfo.processInfo.systemUptime
        while !Task.isCancelled {
            let t = min(1, (ProcessInfo.processInfo.systemUptime - started) / max(length, 0.1))
            let volumes = Self.fadeVolumes(t)
            out.volume = volumes.out
            incoming.volume = volumes.incoming
            if t >= 1 { break }
            try? await Task.sleep(nanoseconds: 33_000_000)
        }
        if !Task.isCancelled { stopFadeNow() }
    }

    /// Ends a crossfade at once (pause, seek, skip, a new track): the outgoing track is
    /// dropped and the active one goes back to full volume.
    private func stopFadeNow() {
        fadeTask?.cancel()
        fadeTask = nil
        guard crossfading else { return }
        crossfading = false
        spare.pause()
        spare.replaceCurrentItem(with: nil)
        spare.volume = 1
        player.volume = 1
    }

    private func tick(_ seconds: Double) {
        guard !seeking, current != nil, seconds.isFinite else { return }
        if seconds > lastPos, seconds - lastPos < 5 { listened += seconds - lastPos }
        if listened >= 5 { failures.played() }
        lastPos = seconds
        position = seconds
        if let d = player.currentItem?.duration.seconds, d.isFinite, d > 0, abs(d - duration) > 0.5 {
            duration = d
            updateNowPlaying()
        }
        if isPlaying, !busy, Date().timeIntervalSince(lastProgressAt) >= 4,
           let report = activeStartReport,
           let body = eventBody("progress") {
            lastProgressAt = Date()
            let gen = generation
            Task {
                guard report === self.activeStartReport, !self.busy else { return }
                await self.sendStartReport(report, timeout: Self.eventTimeout)?.value
                guard report.acknowledged, report === self.activeStartReport,
                      gen == self.generation, !self.busy else { return }
                _ = try? await self.sendEvent(body, timeout: Self.eventTimeout)
            }
        }
        maybeStartCrossfade()
    }

    func clearRecentStarts() {
        recentStarts = []
        UserDefaults.standard.removeObject(forKey: "recentStarts")
    }

    func stop(clearSession: Bool) {
        clock.isAdvancing = false
        cancelPreparation()
        interruptionGeneration = nil
        silenceAuxiliary()
        wantsPlayback = false
        isPlaying = false
        isBuffering = false
        pendingFailure = nil
        stallTask?.cancel()
        clearRecentStarts()
        crossfadeArmed = false
        stopFadeNow()
        generation += 1
        seekSeq += 1
        seeking = false
        requestSeq += 1
        player.pause()
        player.replaceCurrentItem(with: nil)
        itemNotifications.forEach { NotificationCenter.default.removeObserver($0) }
        itemNotifications = []
        itemObservation = nil
        current = nil
        queue = []
        playlist = []
        listName = nil
        radioMood = nil
        position = 0
        duration = 0
        busy = false
        pendingTrackEnd = nil
        repeatTrack = false
        startReport?.cancel()
        startReport = nil
        leaveOffline()
        if clearSession {
            sessionId = nil
            settings.sessionId = nil
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        AudioSessionUse.mainStopped()
    }

    // MARK: - Events

    @discardableResult
    private func postEvent(_ type: String, track: Track) async throws -> EventResult? {
        guard let body = eventBody(type, track: track) else { return nil }
        return try await sendEvent(body)
    }

    private func eventBody(_ type: String, track: Track? = nil, reason: String? = nil) -> [String: Any]? {
        guard !offlineMode, let sid = sessionId, let t = track ?? current else { return nil }
        let isCurrent = t.id == current?.id
        var body: [String: Any] = [
            "type": type,
            "event_id": UUID().uuidString.lowercased(),
            "track_id": t.id,
            "session_id": sid,
            "client_id": settings.clientId,
            "device_id": settings.deviceId,
            "position_sec": isCurrent ? position : 0,
            "duration_sec": isCurrent && duration > 0 ? duration : (t.duration ?? 0),
            "listened_sec": isCurrent ? listened : 0,
        ]
        if let imp = t.impressionId { body["impression_id"] = imp }
        if let reason { body["reason"] = reason }
        return body
    }

    private func sendEvent(_ body: [String: Any], retry: Bool = false,
                           timeout: TimeInterval? = nil) async throws -> EventResult {
        let data: Data
        let started = Date()
        let isRepeat = body["type"] as? String == "track_end" && body["reason"] as? String == "repeat"
        do {
            data = try await api.send("POST", "/api/events", body: body, timeout: timeout)
        } catch let e as APIError where retry && e.status == 0 && networkUp &&
            (isRepeat || Date().timeIntervalSince(started) < 3) {
            // Repeat can recover its committed occurrence even after a timeout.
            // Resend the exact body so the server can deduplicate it.
            try await Task.sleep(nanoseconds: 500_000_000)
            data = try await api.send("POST", "/api/events", body: body, timeout: timeout)
        }
        return try api.decode(EventResult.self, from: data)
    }

    // MARK: - Offline

    /// Plays saved tracks from the phone («Сохранённые» tab); works with or without a connection.
    func playOffline(_ tracks: [Track], startAt index: Int = 0, shuffle: Bool = false) {
        let available = tracks.indices.filter { offline.playableURL(tracks[$0].id) != nil }
        let list = available.map { tracks[$0] }
        if shuffle, !list.isEmpty {
            startOffline(list.shuffled(), at: 0, fallback: false, name: "Сохранённые")
        } else if let start = available.firstIndex(of: index) {
            startOffline(list, at: start, fallback: false, name: "Сохранённые")
        } else {
            app?.show("Файл трека недоступен на телефоне")
        }
    }

    func shuffleOffline() {
        guard offlineMode, !busy else { return }
        let store = offline
        guard localQueue.shuffle(isPlayable: { store.playableURL($0) != nil }) else {
            app?.show("Файл трека недоступен на телефоне")
            return
        }
        playlist = offlineList
        pausedRequest = nil
        loadOffline(at: 0)
    }

    /// Keep the online queue's order for tracks we already have. Saved tracks
    /// outside that queue provide a longer reserve if the outage continues.
    private func enterOfflineFallback() {
        guard !offlineMode else { return }
        let list = Self.offlineQueue(upcoming: upcomingTracks(2), saved: offline.savedTracks.map(\.track).shuffled(),
                                     excluding: current?.id) { self.offline.playableURL($0) != nil }
        startOffline(list, at: 0, fallback: true, name: "Без сети · с телефона")
        app?.show(list.isEmpty ? "Нет сети, а сохранённых треков пока нет" : "Нет сети — играю с телефона")
    }

    nonisolated static func offlineQueue(upcoming: [Track], saved: [Track], excluding currentID: Int?,
                                         isPlayable: (Int) -> Bool) -> [Track] {
        var seen: Set<Int> = currentID.map { [$0] } ?? []
        return (upcoming + saved).filter { isPlayable($0.id) && seen.insert($0.id).inserted }
    }

    nonisolated static func hasOfflineNext<S: Sequence>(upcoming: [Track], saved: S, excluding id: Int?,
                                                       isPlayable: (Int) -> Bool) -> Bool where S.Element == Int {
        upcoming.contains { $0.id != id && isPlayable($0.id) } ||
            saved.contains { $0 != id && isPlayable($0) }
    }

    private func startOffline(_ list: [Track], at index: Int, fallback: Bool, name: String) {
        cancelPreparation()
        let keepPaused = fallback && pausedRequest == requestSeq
        if !fallback { leaveOffline() }
        stallTask?.cancel()
        requestSeq += 1
        if keepPaused { pausedRequest = requestSeq }
        busy = false
        pendingTrackEnd = nil
        offlineMode = true
        localQueue = LocalPlaybackQueue(tracks: list, index: index, automatic: fallback,
                                        interruptedSession: fallback && !fixed ? sessionId : nil,
                                        heard: fallback ? (current.map { Set([$0.id]) } ?? []) : [])
        fixed = true
        playlist = list
        queue = []
        listName = name
        radioMood = nil
        if list.indices.contains(index) {
            loadOffline(at: index)
        } else {
            crossfadeArmed = false
            pause()
            player.replaceCurrentItem(with: nil)
            generation += 1
            seekSeq += 1
            seeking = false
            networkWait = keepPaused ? .paused : .resume
        }
        if fallback { startProbe() }
    }

    private func leaveOffline() {
        probeTask?.cancel()
        offlineMode = false
        localQueue = LocalPlaybackQueue()
        networkWait = .none
    }

    private func loadOffline(at index: Int) {
        networkWait = .none
        let track = localQueue.select(index)
        load(track, autoplay: true)
    }

    private func offlineStep(_ delta: Int) {
        // Back online after an automatic switch: return to the radio at the track boundary.
        if delta > 0, localQueue.canReturn(online: networkUp), !busy {
            returnOnline()
            return
        }
        if delta < 0 {
            if let index = offlineList.indices.prefix(offlineIndex).reversed().first(where: {
                offline.playableURL(offlineList[$0].id) != nil
            }) { loadOffline(at: index) }
        } else if let index = localQueue.nextIndex(isPlayable: { offline.playableURL($0) != nil }) {
            if index < offlineIndex {
                localQueue.tracks = Array(offlineList[index...]) + Array(offlineList[..<index])
                playlist = offlineList
                loadOffline(at: 0)
            } else {
                loadOffline(at: index)
            }
        } else {
            let shouldReturn = wantsPlayback || networkWait == .resume
            pause()
            if offlineFallback { networkWait = shouldReturn ? .resume : .paused }
            app?.show("Конец списка")
        }
    }

    private func returnOnline() {
        let req = nextRequest()
        Task {
            defer { self.finish(req) }
            let payload = try? await self.onlinePlayback(request: req)
            guard req == self.requestSeq else { return }
            if let payload, self.networkUp {
                self.app?.show("Сеть вернулась — снова онлайн-радио")
                self.apply(payload, autoplay: true)
            } else {
                // Link dropped or no eligible track. Avoid retrying immediately from finish().
                self.localQueue.reachable = false
                self.startProbe(waitBeforeChecking: true)
                self.offlineStep(+1)
            }
        }
    }

    private func onlinePlayback(request: Int) async throws -> PlayPayload? {
        let heard = localQueue.heard
        if let sid = localQueue.interruptedSession {
            do {
                let payload: PlayPayload = try await api.get("/api/now",
                    query: [URLQueryItem(name: "session_id", value: sid)], timeout: Self.eventTimeout)
                guard request == requestSeq else { return nil }
                let resumed = try await resumeRadio(payload, avoiding: heard)
                if let resumed { return resumed }
            } catch let error as APIError where error.isNotFound {
                // The server may have expired the old session while we were offline.
            }
        }
        guard request == requestSeq else { return nil }
        let payload: PlayPayload = try await api.post("/api/radio/start", timeout: Self.eventTimeout)
        guard request == requestSeq else { return nil }
        // A small library can run out of unheard tracks over a long outage.
        // The last local track must still not restart at the handoff.
        let excluded = payload.recoveryTrackID(avoiding: heard) != nil ? heard : (current.map { [$0.id] } ?? [])
        return try await resumeRadio(payload, avoiding: excluded)
    }

    private func resumeRadio(_ payload: PlayPayload, avoiding heard: Set<Int>) async throws -> PlayPayload? {
        guard let id = payload.recoveryTrackID(avoiding: heard) else { return nil }
        if payload.current?.id == id { return payload }
        guard let sid = payload.sessionId else { return nil }
        let jumped: PlayPayload = try await api.post("/api/session/jump",
            ["session_id": sid, "track_id": id], timeout: Self.eventTimeout)
        guard let current = jumped.current, !heard.contains(current.id) else { return nil }
        return jumped
    }

    /// Checks every 15 s whether the server answers again. Doesn't rely on NWPathMonitor
    /// alone: Wi-Fi can be "up" while the server is out of reach, and the other way round.
    private func startProbe(waitBeforeChecking: Bool = false) {
        probeTask?.cancel()
        probeTask = Task { [weak self] in
            if waitBeforeChecking { try? await Task.sleep(nanoseconds: 15_000_000_000) }
            while !Task.isCancelled {
                guard let self, self.offlineFallback, !self.localQueue.reachable else { return }
                if self.networkUp, await self.api.ping() {
                    guard !Task.isCancelled, self.offlineFallback, self.networkUp else { return }
                    self.localQueue.reachable = true
                    if self.networkWait.shouldResume(ready: true, busy: self.busy) {
                        self.returnOnline()
                    } else if self.networkWait == .none {
                        self.app?.show("Связь есть — после этого трека включу онлайн-радио")
                    }
                    return
                }
                try? await Task.sleep(nanoseconds: 15_000_000_000)
            }
        }
    }

    /// The next tracks of the current radio or list, as far as the client knows them.
    private func upcomingTracks(_ n: Int) -> [Track] {
        if offlineMode {
            return Array(offlineList.dropFirst(offlineIndex + 1).prefix(n))
        }
        if fixed {
            let i = playlist.firstIndex { $0.position == playlistPosition && $0.id == current?.id }
                ?? playlist.firstIndex { $0.id == current?.id } ?? -1
            return Array(playlist.dropFirst(i + 1).prefix(n))
        }
        return queue.lazy.filter { $0.trackId != self.current?.id }.prefix(n).map(\.asTrack)
    }

    /// Begin while the connection is still available, including after a queue change.
    private func schedulePrefetch() {
        guard !offlineMode, networkUp, settings.prefetchNext else { return }
        offline.prefetch(upcomingTracks(2), keeping: current?.id)
    }

    /// Covers both the EQ asset load and a running player waiting for more data.
    private func watchStall() {
        stallTask?.cancel()
        guard !offlineMode, wantsPlayback, !playingLocalFile,
              let item = (pendingItem ?? player.currentItem) as? MediaItem else { return }
        let gen = generation
        let started = ProcessInfo.processInfo.systemUptime
        stallTask = Task { [weak self, weak item] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 4_000_000_000)
                guard let self, let item, self.stillStalled(item, generation: gen) else { return }
                if self.busy { continue }
                let elapsed = ProcessInfo.processInfo.systemUptime - started
                guard StallAction.shouldCheck(preparing: self.pendingItem === item,
                                              buffering: self.player.timeControlStatus == .waitingToPlayAtSpecifiedRate,
                                              wantsPlayback: self.wantsPlayback, online: self.networkUp,
                                              elapsed: elapsed) else { continue }
                var healthy: Bool?
                if self.networkUp, self.streamFailure(nil) == .media {
                    healthy = await self.api.ping()
                    guard self.stillStalled(item, generation: gen) else { return }
                    if self.busy { continue }
                }
                let idle = ProcessInfo.processInfo.systemUptime - max(started, item.stream.lastDataTime)
                let action = StallAction.decide(online: self.networkUp, failure: self.streamFailure(nil),
                                                healthy: healthy, idle: idle,
                                                serverChanged: self.streamBase != self.settings.baseURL)
                switch action {
                case .wait: continue
                case .stop:
                    self.pause()
                    self.app?.show("Сервер отклонил запрос аудио")
                    return
                case .tryFallback:
                    if let track = self.current, self.api.switchToFallback(after: self.streamBase) {
                        self.app?.show("Основной сервер не отвечает — переключаюсь на резервный")
                        self.load(track, autoplay: true, continuing: true)
                        return
                    }
                case .offline: break
                }
                self.enterOfflineFallback()
                return
            }
        }
    }

    private func stillStalled(_ item: MediaItem, generation gen: Int) -> Bool {
        !Task.isCancelled && generation == gen && wantsPlayback && isBuffering && !offlineMode &&
            (pendingItem === item || (pendingItem == nil && player.currentItem === item &&
                                      player.timeControlStatus == .waitingToPlayAtSpecifiedRate))
    }

    private func observeNetwork() {
        pathMonitor.pathUpdateHandler = { [weak self] path in
            let up = path.status == .satisfied
            Task { @MainActor in self?.networkChanged(up) }
        }
        pathMonitor.start(queue: DispatchQueue(label: "musik.network"))
    }

    private func networkChanged(_ up: Bool) {
        guard up != networkUp else { return }
        networkUp = up
        updateClockAdvancement()
        if up {
            schedulePrefetch()
            if offlineFallback { startProbe() }
            Task { await self.app?.reconnect() }
        } else {
            localQueue.reachable = false
            if !offlineMode, advancingRequest == requestSeq {
                enterOfflineFallback()
            } else if isBuffering {
                watchStall()
            }
        }
    }

    nonisolated private static func serverUnavailable(_ error: Error) -> Bool {
        guard let error = error as? APIError else { return false }
        return (error.status == 0 && error.code == "network") || error.status >= 500
    }

    nonisolated static func isNetworkError(_ error: Error?) -> Bool {
        StreamFailure.classify(error) == .unavailable
    }

    private func streamFailure(_ error: Error?) -> StreamFailure {
        let item = pendingItem ?? player.currentItem
        let code = item?.errorLog()?.events.last?.errorStatusCode
        let stream = (item as? MediaItem)?.stream
        return StreamFailure.classify(stream?.networkFailure ?? error ?? item?.error, http: stream?.httpFailure, log: code)
    }

    // MARK: - System integration

    private func configureAudioSession() {
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default)
    }

    private func activateAudioSession() {
        AudioSessionUse.mainStarted()
    }

    private func configureRemoteCommands() {
        guard remoteTargets.isEmpty else { return }
        let c = MPRemoteCommandCenter.shared()
        let commands: [(MPRemoteCommand, TransportAction)] = [
            (c.playCommand, .play), (c.pauseCommand, .pause), (c.togglePlayPauseCommand, .toggle),
            (c.nextTrackCommand, .next), (c.previousTrackCommand, .previous),
            (c.changePlaybackPositionCommand, .seek), (c.likeCommand, .like), (c.dislikeCommand, .dislike)
        ]
        for (command, action) in commands {
            remoteTargets.append((command, register(command, action)))
        }
        c.skipForwardCommand.isEnabled = false
        c.skipBackwardCommand.isEnabled = false
        c.likeCommand.localizedTitle = "Нравится"
        c.likeCommand.localizedShortTitle = "Нравится"
        c.dislikeCommand.localizedTitle = "Не нравится, дальше"
        c.dislikeCommand.localizedShortTitle = "Не нравится"
    }

    nonisolated private func register(_ command: MPRemoteCommand, _ action: TransportAction) -> Any {
        command.addTarget { [weak self] event in
            let time = (event as? MPChangePlaybackPositionCommandEvent)?.positionTime
            let timestamp = event.timestamp
            let accept: @MainActor () -> MPRemoteCommandHandlerStatus = { [weak self] in
                self?.handle(action, time: time, timestamp: timestamp) ?? .noActionableNowPlayingItem
            }
            if Thread.isMainThread { return MainActor.assumeIsolated { accept() } }
            return DispatchQueue.main.sync { MainActor.assumeIsolated { accept() } }
        }
    }

    private func canNavigate(previous: Bool) -> Bool {
        if offlineMode {
            if previous {
                return position > 3 || offlineIndex == 0 || offlineList.prefix(offlineIndex).contains {
                    offline.playableURL($0.id) != nil
                }
            }
            return localQueue.canReturn(online: networkUp) ||
                localQueue.nextIndex(isPlayable: { offline.playableURL($0) != nil }) != nil
        }
        let online = networkUp && sessionId != nil
        if previous {
            return position > 3 || (online && (!fixed || (playlistPosition ?? 0) > 0))
        }
        if !networkUp {
            return Self.hasOfflineNext(upcoming: upcomingTracks(2), saved: offline.saved.keys,
                                       excluding: current?.id) { offline.playableURL($0) != nil }
        }
        return online && (!fixed || playlist.contains { ($0.position ?? -1) > (playlistPosition ?? -1) })
    }

    private func handle(_ action: TransportAction, time: Double?, timestamp: TimeInterval) -> MPRemoteCommandHandlerStatus {
        guard !AudioSessionUse.hasAuxiliary, timestamp == 0 || timestamp >= loadedAt else { return .commandFailed }
        let online = !offlineMode && networkUp && sessionId != nil
        let playable = networkWait != .none || pendingItem != nil || playingLocalFile || online
        let navigate = (action == .next || action == .previous) && canNavigate(previous: action == .previous)
        let seekable = time.map { t in
            t.isFinite && t >= 0 && t <= duration && duration > 0 && !seeking && pendingItem == nil
                && player.currentItem?.status == .readyToPlay
                && (playingLocalFile || player.currentItem?.seekableTimeRanges.contains {
                    let range = $0.timeRangeValue
                    return t >= range.start.seconds && t <= range.end.seconds + 0.01
                } == true)
        } ?? false
        let effective: TransportAction = action == .toggle && (wantsPlayback || networkWait == .resume) ? .pause : action
        let status = effective.status(hasTrack: current != nil, busy: busy, playable: playable,
                                      canNavigate: navigate, canRate: online && app != nil && !ratingPending,
                                      seekable: seekable)
        guard status == .success else { return status }
        switch effective {
        case .play, .toggle: if !wantsPlayback { resume() }
        case .pause: pause()
        case .next: skip()
        case .previous: back()
        case .seek: if let time { seek(to: time) }
        case .like: like()
        case .dislike: dislikeAndSkip()
        }
        return .success
    }

    deinit {
        for (command, token) in remoteTargets { command.removeTarget(token) }
        for token in itemNotifications { NotificationCenter.default.removeObserver(token) }
        if let routeObserver { NotificationCenter.default.removeObserver(routeObserver) }
        if let interruptionObserver { NotificationCenter.default.removeObserver(interruptionObserver) }
        if let timeObserver { timeObserverOwner?.removeTimeObserver(timeObserver) }
        pathMonitor.cancel()
        preparing?.cancel()
        fadeTask?.cancel()
        stallTask?.cancel()
        probeTask?.cancel()
    }

    private func updateFeedbackCommands() {
        let c = MPRemoteCommandCenter.shared()
        c.likeCommand.isActive = isFavorite
        c.dislikeCommand.isActive = disliked
    }

    private func updateNowPlaying() {
        guard let t = current else {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            return
        }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: t.displayTitle,
            MPMediaItemPropertyArtist: t.displayArtist,
            MPMediaItemPropertyPlaybackDuration: duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: position,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1.0 : 0.0,
        ]
        if let album = t.album.nonEmpty { info[MPMediaItemPropertyAlbumTitle] = album }
        if let art = nowPlayingArtwork { info[MPMediaItemPropertyArtwork] = art }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        updateFeedbackCommands()
    }

    private func loadNowPlayingArtwork(for track: Track) {
        artworkTask?.cancel()
        if let img = offline.artwork(track.id) {
            nowPlayingArtwork = Self.makeArtwork(img)
            updateNowPlaying()
            return
        }
        guard let url = api.artworkURL(trackId: track.id, width: 640) else { return }
        artworkTask = Task {
            guard let img = await ImageLoader.shared.image(url),
                  !Task.isCancelled, self.current?.id == track.id else { return }
            self.nowPlayingArtwork = Self.makeArtwork(img)
            self.updateNowPlaying()
        }
    }

    /// Built outside the main actor: MediaPlayer calls the handler on its own queue.
    nonisolated private static func makeArtwork(_ image: UIImage) -> MPMediaItemArtwork {
        MPMediaItemArtwork(boundsSize: image.size) { _ in image }
    }
}

/// Playback position and duration, published separately from `PlayerController`.
@MainActor
final class PlaybackClock: ObservableObject {
    nonisolated static func shouldAdvance(status: AVPlayer.TimeControlStatus, seeking: Bool) -> Bool {
        status == .playing && !seeking
    }
    private(set) var sampledAt = ProcessInfo.processInfo.systemUptime
    @Published var position: Double = 0 {
        didSet { sampledAt = ProcessInfo.processInfo.systemUptime }
    }
    @Published var duration: Double = 0
    @Published var isAdvancing = false {
        didSet { if oldValue != isAdvancing { sampledAt = ProcessInfo.processInfo.systemUptime } }
    }

    // Only the progress indicators use this estimate. Actual position stays authoritative.
    func displayPosition(now: TimeInterval = ProcessInfo.processInfo.systemUptime, interpolate: Bool) -> Double {
        Self.displayPosition(position: position, duration: duration, elapsed: now - sampledAt,
                             interpolate: interpolate && isAdvancing)
    }

    nonisolated static func displayPosition(position: Double, duration: Double, elapsed: Double,
                                            interpolate: Bool) -> Double {
        guard position.isFinite, duration.isFinite, duration > 0 else { return 0 }
        let lead = interpolate && elapsed.isFinite ? min(0.5, max(0, elapsed)) : 0
        return min(duration, max(0, position + lead))
    }
}
