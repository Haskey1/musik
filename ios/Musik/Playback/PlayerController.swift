import AVFoundation
import MediaPlayer
import Network
import UIKit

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
    @Published private(set) var maturity: String?
    @Published private(set) var isPlaying = false
    @Published private(set) var isBuffering = false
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
    private var startSent = false
    private var listened: Double = 0
    private var lastPos: Double = 0
    private var lastProgressAt = Date.distantPast
    private var failStreak = 0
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
    private var interruptionObserver: NSObjectProtocol?

    // Offline playback: a local list played without server events.
    private var offlineList: [Track] = []
    private var offlineIndex = 0
    private var playlistPosition: Int?
    /// Entered automatically because the server went away (vs. «Сохранённые» chosen by hand);
    /// only then does the player switch back to online radio when the network returns.
    private var offlineFallback = false
    private var interruptedRadioSession: String?
    private var offlineHeard: Set<Int> = []
    private var waitingForNetwork = false
    /// While playing saved tracks because the server was gone: the server answers again,
    /// so the next track boundary switches back to online radio.
    private var serverReachable = false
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
        var body: [String: Any] = [:]
        if let seed { body["seed_track_id"] = seed }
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
            guard offlineList.indices.contains(index), offlineList[index].id == trackId,
                  index != offlineIndex, offline.playableURL(trackId) != nil else { return }
            loadOffline(at: index)
            return
        }
        guard let sid = sessionId, trackId != current?.id else { return }
        start {
            try await self.api.post("/api/session/jump", ["session_id": sid, "index": index, "track_id": trackId])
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

    private var startReport: Task<Void, Never>?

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
        sessionId = id
        settings.sessionId = id
    }

    // MARK: - Transport

    func togglePlay() {
        if isPlaying {
            stopFadeNow()
            player.pause()
        } else {
            resume()
        }
    }

    func resume() {
        if waitingForNetwork {
            offlineStep(+1)
            return
        }
        guard let track = current else { return }
        if player.currentItem == nil || player.currentItem?.status == .failed {
            if offlineMode, offline.playableURL(track.id) == nil {
                offlineStep(+1)
                return
            }
            load(track, autoplay: true)
            return
        }
        activateAudioSession()
        player.play()
        if !startSent { sendStart(track) }
    }

    func pause() {
        stopFadeNow()
        player.pause()
    }

    func toggleRepeat() {
        repeatTrack.toggle()
    }

    func seek(to seconds: Double) {
        seek(to: seconds, playAfterSeeking: false)
    }

    private func seek(to seconds: Double, playAfterSeeking: Bool) {
        guard player.currentItem != nil else { return }
        stopFadeNow()
        let target = max(0, duration > 0 ? min(seconds, duration - 0.25) : seconds)
        seekSeq += 1
        let seekID = seekSeq
        seeking = true
        position = target
        lastPos = target
        player.seek(to: CMTime(seconds: target, preferredTimescale: 600),
                    toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] finished in
            Task { @MainActor in
                guard let self, self.seekSeq == seekID else { return }
                self.seeking = false
                self.lastPos = self.player.currentTime().seconds
                if finished, playAfterSeeking { self.player.play() }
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
        guard gen == generation, current != nil else { return }
        if repeatTrack, !crossfadeArmed {
            seek(to: 0, playAfterSeeking: true)
            return
        }
        if offlineMode {
            offlineStep(+1)
            return
        }
        if busy {
            if advancingRequest != requestSeq { pendingTrackEnd = gen }
            return
        }
        finishTrack(event: "track_end", reason: "completed")
    }

    private func finishTrack(event: String, reason: String) {
        guard !busy, let track = current, let body = eventBody(event, track: track, reason: reason) else { return }
        if !networkUp {
            enterOfflineFallback()
            return
        }
        let report = startReport
        let req = nextRequest()
        advancingRequest = req
        // While online, the outcome determines the server's next track and impression.
        // If a cached track is ready, spend less time waiting before falling back to it.
        let cachedNext = upcomingTracks(1).first.map { offline.playableURL($0.id) != nil } ?? false
        let timeout: TimeInterval = cachedNext ? 3 : Self.eventTimeout
        if event == "skip" { player.pause() }
        Task {
            defer {
                if self.advancingRequest == req { self.advancingRequest = nil }
                if req == self.requestSeq { self.crossfadeArmed = false }
                self.finish(req)
            }
            do {
                await report?.value
                guard req == self.requestSeq else { return }
                let res = try await self.sendEvent(body, retry: true, timeout: timeout)
                guard req == self.requestSeq else { return }
                self.advance(with: res)
            } catch {
                guard req == self.requestSeq else { return }
                if Self.serverUnavailable(error) {
                    self.enterOfflineFallback()
                } else {
                    self.app?.show(error)
                    if event == "skip" { self.player.play() }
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
            player.pause()
            app?.show("Конец плейлиста")
        }
    }

    private func applyLists(_ res: EventResult) {
        if let sid = res.sessionId { setSession(sid) }
        if let m = res.maturity { maturity = m }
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
    func like() {
        guard let track = current, let app else { return }
        let gen = generation
        Task {
            let liked = await app.toggleFavoriteTrack(track.id, track: track)
            self.updateFeedbackCommands()
            if liked == true, gen == self.generation,
               let res = try? await self.postEvent("like", track: track), gen == self.generation, !self.busy {
                self.applyLists(res)
                self.schedulePrefetch()
            }
        }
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
        Task {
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
            var options: [String: Any] = [:]
            let headers = api.authHeaders()
            if !headers.isEmpty { options["AVURLAssetHTTPHeaderFieldsKey"] = headers }
            let cookies = api.cookies(for: url)
            if !cookies.isEmpty { options[AVURLAssetHTTPCookiesKey] = cookies }
            item = AVPlayerItem(asset: AVURLAsset(url: url, options: options))
        }
        let fadeLength = armedFadeLength(autoplay: autoplay)
        crossfadeArmed = false
        if fadeLength == nil { stopFadeNow() }
        stallTask?.cancel()
        generation += 1
        seekSeq += 1
        seeking = false
        playingLocalFile = local != nil
        let gen = generation
        let meter = PlaybackAudioMeter()
        audioMeter = meter
        current = track
        let resumeAt = continuing ? position : 0
        if !continuing {
            disliked = false
            startSent = false
            startReport = nil
            listened = 0
        }
        position = resumeAt
        duration = track.duration ?? (continuing ? duration : 0)
        lastPos = resumeAt
        lastProgressAt = Date()

        Equalizer.attach(to: item, meter: meter)
        observe(item, gen: gen)
        if let fadeLength {
            startCrossfade(into: item, length: fadeLength)
        } else {
            player.replaceCurrentItem(with: item)
        }
        if resumeAt > 0 { seek(to: resumeAt) }
        schedulePrefetch()

        nowPlayingArtwork = nil
        updateNowPlaying()
        loadNowPlayingArtwork(for: track)

        if autoplay {
            activateAudioSession()
            player.play()
            if !startSent { sendStart(track) }
        }
    }

    private func sendStart(_ track: Track) {
        startSent = true
        guard let body = eventBody("track_start", track: track) else { return }
        startReport = Task { _ = try? await self.sendEvent(body, retry: true, timeout: Self.eventTimeout) }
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
        itemObservation = item.observe(\.status, options: [.new]) { [weak self] item, _ in
            let status = item.status
            let error = item.error
            Task { @MainActor in
                guard let self, gen == self.generation else { return }
                switch status {
                case .readyToPlay:
                    self.failStreak = 0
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
        if !offlineMode, !playingLocalFile, networkUp, Self.isNetworkError(error), api.switchToFallback() {
            app?.show("Основной сервер недоступен — переключаюсь на резервный")
            load(track, autoplay: true, continuing: true)
            return
        }
        if !offlineMode, !playingLocalFile, !networkUp || Self.isNetworkError(error) {
            enterOfflineFallback()
            return
        }
        failStreak += 1
        app?.show("Не удалось воспроизвести «\(track.displayTitle)»")
        // Unsupported codec or a missing file: move on, but don't spin through a broken library.
        if offlineMode, failStreak <= 3 {
            offlineStep(+1)
        } else if !offlineMode, failStreak <= 3 {
            skip()
        } else {
            player.pause()
        }
    }

    private func observePlayer() {
        attachObservers(to: player)
        interruptionObserver = NotificationCenter.default.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            guard let info = note.userInfo,
                  let raw = info[AVAudioSessionInterruptionTypeKey] as? UInt,
                  AVAudioSession.InterruptionType(rawValue: raw) == .ended,
                  let optRaw = info[AVAudioSessionInterruptionOptionKey] as? UInt,
                  AVAudioSession.InterruptionOptions(rawValue: optRaw).contains(.shouldResume)
            else { return }
            Task { @MainActor in self?.resume() }
        }
    }

    private func attachObservers(to p: AVPlayer) {
        timeObserver = p.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.5, preferredTimescale: 600), queue: .main) { [weak self, weak p] time in
            let seconds = time.seconds
            let item = p?.currentItem
            Task { @MainActor in
                guard let self, self.player === p, self.player.currentItem === item else { return }
                self.tick(seconds)
            }
        }
        timeObserverOwner = p
        statusObservation = p.observe(\.timeControlStatus, options: [.initial, .new]) { [weak self] player, _ in
            let status = player.timeControlStatus
            Task { @MainActor in
                guard let self, self.player === player, player.timeControlStatus == status else { return }
                let playing = status != .paused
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
    private func runFade(out: AVPlayer, into incoming: AVPlayer, length: Double) async {
        var waited = 0.0
        while incoming.timeControlStatus != .playing, waited < 4 {
            try? await Task.sleep(nanoseconds: 50_000_000)
            waited += 0.05
            if Task.isCancelled { return }
        }
        let started = Date()
        while !Task.isCancelled {
            let t = min(1, Date().timeIntervalSince(started) / max(length, 0.1))
            out.volume = Float(cos(t * .pi / 2))
            incoming.volume = Float(sin(t * .pi / 2))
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
        lastPos = seconds
        position = seconds
        if let d = player.currentItem?.duration.seconds, d.isFinite, d > 0, abs(d - duration) > 0.5 {
            duration = d
            updateNowPlaying()
        }
        if isPlaying, startSent, !busy, Date().timeIntervalSince(lastProgressAt) >= 4,
           let body = eventBody("progress") {
            lastProgressAt = Date()
            let report = startReport
            let gen = generation
            Task {
                await report?.value
                guard gen == self.generation, !self.offlineMode, !self.busy else { return }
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
        do {
            data = try await api.send("POST", "/api/events", body: body, timeout: timeout)
        } catch let e as APIError where retry && e.status == 0 && Date().timeIntervalSince(started) < 3 {
            // A quick failure (dropped connection) is worth one more try — same event_id,
            // the server deduplicates. A slow one is not: that is a bad network, and
            // waiting longer only means silence.
            _ = e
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

    /// Keep the online queue's order for tracks we already have. Saved tracks
    /// outside that queue provide a longer reserve if the outage continues.
    private func enterOfflineFallback() {
        guard !offlineMode else { return }
        let list = Self.offlineQueue(upcoming: upcomingTracks(2), saved: offline.savedTracks.map(\.track).shuffled(),
                                     excluding: current?.id) { self.offline.playableURL($0) != nil }
        interruptedRadioSession = fixed ? nil : sessionId
        offlineHeard = current.map { [$0.id] } ?? []
        startOffline(list, at: 0, fallback: true, name: "Без сети · с телефона")
        app?.show(list.isEmpty ? "Нет сети, а сохранённых треков пока нет" : "Нет сети — играю с телефона")
    }

    nonisolated static func offlineQueue(upcoming: [Track], saved: [Track], excluding currentID: Int?,
                                         isPlayable: (Int) -> Bool) -> [Track] {
        var seen: Set<Int> = currentID.map { [$0] } ?? []
        return (upcoming + saved).filter { isPlayable($0.id) && seen.insert($0.id).inserted }
    }

    private func startOffline(_ list: [Track], at index: Int, fallback: Bool, name: String) {
        if !fallback { leaveOffline() }
        stallTask?.cancel()
        requestSeq += 1
        busy = false
        pendingTrackEnd = nil
        offlineMode = true
        offlineFallback = fallback
        offlineList = list
        offlineIndex = index
        fixed = true
        playlist = list
        queue = []
        listName = name
        if list.indices.contains(index) {
            loadOffline(at: index)
        } else {
            crossfadeArmed = false
            pause()
            player.replaceCurrentItem(with: nil)
            generation += 1
            seekSeq += 1
            seeking = false
            waitingForNetwork = true
        }
        if fallback { startProbe() }
    }

    private func leaveOffline() {
        probeTask?.cancel()
        serverReachable = false
        offlineMode = false
        offlineFallback = false
        offlineList = []
        offlineIndex = 0
        interruptedRadioSession = nil
        offlineHeard = []
        waitingForNetwork = false
    }

    private func loadOffline(at index: Int) {
        offlineIndex = index
        waitingForNetwork = false
        let track = offlineList[index]
        if offlineFallback { offlineHeard.insert(track.id) }
        load(track, autoplay: true)
    }

    private func offlineStep(_ delta: Int) {
        // Back online after an automatic switch: return to the radio at the track boundary.
        if delta > 0, offlineFallback, networkUp, serverReachable, !busy {
            returnOnline()
            return
        }
        let indices = delta > 0 ? Array(offlineList.indices.dropFirst(offlineIndex + 1))
                                : Array(offlineList.indices.prefix(offlineIndex).reversed())
        if let index = indices.first(where: { offline.playableURL(offlineList[$0].id) != nil }) {
            loadOffline(at: index)
        } else if delta > 0, offlineFallback,
                  let index = offlineList.indices.shuffled().first(where: {
                      offlineList[$0].id != current?.id && offline.playableURL(offlineList[$0].id) != nil
                  }) {
            // Restart the list at a different track when the outage outlasts the queue.
            offlineList = Array(offlineList[index...]) + Array(offlineList[..<index])
            playlist = offlineList
            loadOffline(at: 0)
        } else if delta > 0 {
            player.pause()
            waitingForNetwork = offlineFallback
            app?.show("Конец списка")
        }
    }

    private func returnOnline() {
        let req = nextRequest()
        Task {
            defer { self.finish(req) }
            do {
                let payload = try await self.onlinePlayback(request: req)
                guard req == self.requestSeq else { return }
                if let payload {
                    self.app?.show("Сеть вернулась — снова онлайн-радио")
                    self.apply(payload, autoplay: true)
                } else {
                    self.offlineStep(+1)
                }
            } catch {
                guard req == self.requestSeq else { return }
                // Not reachable after all: keep playing from the phone and keep checking.
                self.serverReachable = false
                self.startProbe(waitBeforeChecking: true)
                self.offlineStep(+1)
            }
        }
    }

    private func onlinePlayback(request: Int) async throws -> PlayPayload? {
        let heard = offlineHeard
        if let sid = interruptedRadioSession {
            do {
                let payload: PlayPayload = try await api.get("/api/now",
                    query: [URLQueryItem(name: "session_id", value: sid)], timeout: Self.eventTimeout)
                guard request == requestSeq else { return nil }
                if let resumed = try await resumeRadio(payload, avoiding: heard) { return resumed }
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
        probeTask = Task {
            if waitBeforeChecking { try? await Task.sleep(nanoseconds: 15_000_000_000) }
            while !Task.isCancelled && self.offlineFallback && !self.serverReachable {
                if self.networkUp, await self.api.ping() {
                    guard !Task.isCancelled, self.offlineFallback, self.networkUp else { return }
                    self.serverReachable = true
                    if self.waitingForNetwork, !self.busy {
                        self.returnOnline()
                    } else {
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

    /// A streamed track stopped to buffer. Give it a short chance to recover.
    private func watchStall() {
        stallTask?.cancel()
        guard !offlineMode, current != nil, !playingLocalFile else { return }
        let gen = generation
        stallTask = Task {
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            guard !Task.isCancelled, gen == self.generation, self.isBuffering, !self.offlineMode else { return }
            if !self.networkUp {
                self.enterOfflineFallback()
                return
            }
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            guard !Task.isCancelled, gen == self.generation, self.isBuffering, !self.offlineMode else { return }
            if let track = self.current, self.api.switchToFallback() {
                self.app?.show("Основной сервер не отвечает — переключаюсь на резервный")
                self.load(track, autoplay: true, continuing: true)
                return
            }
            self.enterOfflineFallback()
        }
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
        if up {
            schedulePrefetch()
            if offlineFallback { startProbe() }
            Task { await self.app?.reconnect() }
        } else {
            serverReachable = false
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

    nonisolated private static func isNetworkError(_ error: Error?) -> Bool {
        guard let error else { return false }
        if error is URLError { return true }
        return (error as NSError).domain == NSURLErrorDomain
    }

    // MARK: - System integration

    private func configureAudioSession() {
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default)
    }

    private func activateAudioSession() {
        try? AVAudioSession.sharedInstance().setActive(true)
    }

    private func configureRemoteCommands() {
        let c = MPRemoteCommandCenter.shared()
        c.playCommand.addTarget { [weak self] _ in
            self?.resume()
            return .success
        }
        c.pauseCommand.addTarget { [weak self] _ in
            self?.pause()
            return .success
        }
        c.togglePlayPauseCommand.addTarget { [weak self] _ in
            self?.togglePlay()
            return .success
        }
        c.nextTrackCommand.addTarget { [weak self] _ in
            self?.skip()
            return .success
        }
        c.previousTrackCommand.addTarget { [weak self] _ in
            self?.back()
            return .success
        }
        c.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let e = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            self?.seek(to: e.positionTime)
            return .success
        }
        c.skipForwardCommand.isEnabled = false
        c.skipBackwardCommand.isEnabled = false
        // Like / dislike outside the app: lock screen, Control Center, CarPlay «Now Playing».
        c.likeCommand.localizedTitle = "Нравится"
        c.likeCommand.localizedShortTitle = "Нравится"
        c.likeCommand.addTarget { [weak self] _ in
            self?.like()
            return .success
        }
        c.dislikeCommand.localizedTitle = "Не нравится, дальше"
        c.dislikeCommand.localizedShortTitle = "Не нравится"
        c.dislikeCommand.addTarget { [weak self] _ in
            self?.dislikeAndSkip()
            return .success
        }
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
    @Published var position: Double = 0
    @Published var duration: Double = 0
}
