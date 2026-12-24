import Foundation
import UIKit

/// A track kept on the phone for listening without a connection.
struct SavedTrack: Codable, Identifiable, Hashable, Sendable {
    var id: Int
    var artist: String?
    var title: String?
    var album: String?
    var duration: Double?
    /// File name inside the offline folder ("123.m4a").
    var file: String
    var bytes: Int64
    var savedAt: Date
    /// Saved automatically because the track was liked; removed again when the like goes.
    var auto: Bool
    var replacementRevision: String? = nil

    var track: Track {
        Track(id: id, artist: artist, title: title, album: album, duration: duration)
    }
}

/// Audio files on the device, in two places:
///
/// * **Saved** (Application Support/Offline): tracks the user saved or liked. Kept until
///   removed, listed in the «Сохранённые» tab, played when there is no connection.
/// * **Prefetch** (Caches/Prefetch): the next couple of tracks of the current radio or
///   playlist, downloaded ahead so a dropped connection does not stop playback. A small
///   rolling cache; iOS may also clear it when space runs low.
///
/// Files are fetched with the same stream URL as playback (mobile quality when that
/// setting is on), so a saved track sounds exactly like a streamed one.
@MainActor
final class OfflineStore: ObservableObject {
    static let shared = OfflineStore()

    @Published private(set) var saved: [Int: SavedTrack] = [:]
    @Published private(set) var downloading: Set<Int> = []
    @Published private(set) var artworkRevisions: [Int: String] = [:]
    @Published var autoSaveFavorites: Bool {
        didSet { if persistsPreferences { UserDefaults.standard.set(autoSaveFavorites, forKey: "autoSaveFavorites") } }
    }

    weak var api: APIClient?

    private let persistsPreferences: Bool
    private let savedDir: URL
    private let prefetchDir: URL
    private var prefetched: [Int: URL] = [:]
    private var prefetching: Set<Int> = []
    private var prefetchProtected: Set<Int> = []
    private var replacementRevisions: [Int: String] = [:]
    private var refreshingReplacements: [Int: Task<Void, Never>] = [:]
    private var replacementDurations: [Int: Double] = [:]
    private var pending: [(track: Track, auto: Bool)] = []
    private var activeSave: Task<Void, Never>?
    private var activeIntent: (id: Int, auto: Bool)?
    private let testTransfer: ((Track, URL, String?) async -> URL?)?
    private let testRevision: ((Int) async -> String?)?
    private let persist: (Data, URL) throws -> Void
    private var worker: Task<Void, Never>?
    private let prefetchLimit = 8

    init(root: URL? = nil,
         persist: @escaping (Data, URL) throws -> Void = { try $0.write(to: $1, options: .atomic) },
         transfer: ((Track, URL, String?) async -> URL?)? = nil,
         revision: ((Int) async -> String?)? = nil) {
        self.persist = persist
        persistsPreferences = root == nil
        testTransfer = transfer
        testRevision = revision
        let fm = FileManager.default
        let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let caches = fm.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        savedDir = (root ?? support).appendingPathComponent("Offline", isDirectory: true)
        prefetchDir = (root ?? caches).appendingPathComponent("Prefetch", isDirectory: true)
        try? fm.createDirectory(at: savedDir, withIntermediateDirectories: true)
        try? fm.createDirectory(at: prefetchDir, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var dir = savedDir
        try? dir.setResourceValues(values)

        autoSaveFavorites = root == nil ? (UserDefaults.standard.object(forKey: "autoSaveFavorites") as? Bool ?? true) : true
        loadIndex()
        artworkRevisions = saved.compactMapValues(\.replacementRevision)
        for url in (try? fm.contentsOfDirectory(at: prefetchDir, includingPropertiesForKeys: nil)) ?? [] {
            if let id = Int(url.deletingPathExtension().lastPathComponent) { prefetched[id] = url }
        }
    }

    // MARK: Queries

    func isSaved(_ id: Int) -> Bool { saved[id] != nil }

    /// Saved tracks, newest first.
    var savedTracks: [SavedTrack] { saved.values.sorted { $0.savedAt > $1.savedAt } }

    var totalBytes: Int64 { saved.values.reduce(0) { $0 + $1.bytes } }

    /// A local file for this track, saved or prefetched; nil when it has to be streamed.
    func playableURL(_ id: Int) -> URL? {
        if let s = saved[id] {
            let url = savedDir.appendingPathComponent(s.file)
            if FileManager.default.fileExists(atPath: url.path) { return url }
        }
        if let url = prefetched[id], FileManager.default.fileExists(atPath: url.path) { return url }
        return nil
    }

    func artwork(_ id: Int) -> UIImage? {
        let url = savedDir.appendingPathComponent("\(id).jpg")
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return UIImage(contentsOfFile: url.path)
    }

    private nonisolated static let thumbs = NSCache<NSString, UIImage>()

    /// Cover of a saved track for a list row: read and shrunk off the main thread, then
    /// kept in memory, so scrolling does not stutter on disk reads and JPEG decoding.
    nonisolated static func savedArtwork(_ id: Int, size: Int) async -> UIImage? {
        let key = "\(id)@\(size)" as NSString
        if let hit = thumbs.object(forKey: key) { return hit }
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let url = support.appendingPathComponent("Offline/\(id).jpg")
        let image: UIImage? = await Task.detached(priority: .userInitiated) {
            guard let data = try? Data(contentsOf: url), let full = UIImage(data: data) else { return nil }
            let side = CGFloat(max(size, 96))  // same pixel size the server would send
            return full.preparingThumbnail(of: CGSize(width: side, height: side)) ?? full
        }.value
        if let image { thumbs.setObject(image, forKey: key) }
        return image
    }

    // MARK: Saving

    func save(_ track: Track, auto: Bool = false) {
        if var record = saved[track.id] {
            if !auto && record.auto {
                record.auto = false
                var next = saved
                next[track.id] = record
                if !commit(next) { AppToast.show("Не удалось обновить сохранение") }
            }
            return
        }
        if activeIntent?.id == track.id {
            if !auto { activeIntent?.auto = false }
            return
        }
        if let index = pending.firstIndex(where: { $0.track.id == track.id }) {
            if !auto { pending[index].auto = false }
            return
        }
        pending.append((track, auto))
        runQueue()
    }

    private func cancelSaves(_ ids: Set<Int>, autoOnly: Bool) {
        pending.removeAll { ids.contains($0.track.id) && (!autoOnly || $0.auto) }
        if let intent = activeIntent, ids.contains(intent.id), !autoOnly || intent.auto {
            activeIntent = nil
            activeSave?.cancel()
        }
    }

    private func removeSaved(_ ids: Set<Int>) {
        let removed = ids.compactMap { saved[$0] }
        guard !removed.isEmpty else { return }
        guard commit(saved.filter { !ids.contains($0.key) }) else {
            AppToast.show("Не удалось обновить список сохранённых треков")
            return
        }
        var failed = false
        for item in removed {
            for name in [item.file, "\(item.id).jpg"] {
                do { try FileManager.default.removeItem(at: savedDir.appendingPathComponent(name)) }
                catch let error as CocoaError where error.code == .fileNoSuchFile { }
                catch { failed = true }
            }
        }
        Self.thumbs.removeAllObjects()
        if failed { AppToast.show("Часть файлов не удалось удалить с устройства") }
    }

    func remove(_ id: Int) {
        cancelSaves([id], autoOnly: false)
        removeSaved([id])
    }

    func removeAll() {
        var ids = Set(saved.keys).union(pending.map { $0.track.id })
        if let activeIntent { ids.insert(activeIntent.id) }
        cancelSaves(ids, autoOnly: false)
        removeSaved(ids)
    }

    func favoriteChanged(_ track: Track, favorited: Bool) {
        if favorited {
            if autoSaveFavorites { save(track, auto: true) }
        } else {
            cancelSaves([track.id], autoOnly: true)
            if autoSaveFavorites, saved[track.id]?.auto == true { removeSaved([track.id]) }
        }
    }

    func cancelAutomaticSaves() {
        var ids = Set(pending.filter { $0.auto }.map { $0.track.id })
        if let activeIntent, activeIntent.auto { ids.insert(activeIntent.id) }
        cancelSaves(ids, autoOnly: true)
    }

    func syncFavorites(_ tracks: [Track]) {
        guard autoSaveFavorites else { return }
        let ids = Set(tracks.map(\.id))
        var obsolete = Set(pending.filter { $0.auto && !ids.contains($0.track.id) }.map { $0.track.id })
        if let activeIntent, activeIntent.auto && !ids.contains(activeIntent.id) { obsolete.insert(activeIntent.id) }
        cancelSaves(obsolete, autoOnly: true)
        // A favorites snapshot may belong to a different account. Only an explicit unlike removes a saved file.
        for track in tracks where saved[track.id] == nil { save(track, auto: true) }
    }

    /// Keep a user's saved copy playable until the replacement finishes downloading.
    func refreshReplacedTrack(_ id: Int, duration: Double, revision: String) {
        guard !revision.isEmpty else { return }
        if replacementRevisions[id] != revision {
            replacementRevisions[id] = revision
            artworkRevisions[id] = revision
            if let cached = prefetched.removeValue(forKey: id) {
                try? FileManager.default.removeItem(at: cached)
            }
        }
        replacementDurations[id] = duration
        refreshReplacementIfNeeded(id)
    }

    private func refreshReplacementIfNeeded(_ id: Int) {
        guard let revision = replacementRevisions[id], let old = saved[id],
              old.replacementRevision != revision, refreshingReplacements[id] == nil else { return }
        refreshingReplacements[id] = Task { [weak self] in
            guard let self else { return }
            defer {
                self.refreshingReplacements[id] = nil
                if self.replacementRevisions[id] != revision { self.refreshReplacementIfNeeded(id) }
            }
            guard let file = await self.fetchAudio(old.track, into: self.savedDir, revision: revision) else { return }
            guard let current = self.saved[id], current.file == old.file,
                  self.replacementRevisions[id] == revision,
                  await self.observedRevision(id) == revision,
                  let latest = self.saved[id], latest.file == current.file,
                  self.replacementRevisions[id] == revision else {
                try? FileManager.default.removeItem(at: file)
                return
            }
            var track = latest.track
            track.duration = self.replacementDurations[id] ?? track.duration
            if self.install(track, file: file, auto: latest.auto, revision: revision, savedAt: latest.savedAt) {
                await self.fetchArtwork(id)
            } else {
                AppToast.show("Не удалось обновить сохранённую версию трека")
            }
        }
    }

    private func observedRevision(_ id: Int) async -> String? {
        if let testRevision { return await testRevision(id) }
        guard let api, let metadata = try? await api.trackReplacement(id, timeout: 3),
              metadata.status == "replaced", !metadata.revision.isEmpty else { return nil }
        return metadata.revision
    }

    private func runQueue() {
        guard worker == nil else { return }
        worker = Task { [weak self] in
            while let self, !self.pending.isEmpty {
                let job = self.pending.removeFirst()
                let id = job.track.id
                self.activeIntent = (id, job.auto)
                self.downloading.insert(id)
                let task = Task { await self.download(job.track) }
                self.activeSave = task
                await task.value
                self.activeIntent = nil
                self.activeSave = nil
                self.downloading.remove(id)
            }
            self?.worker = nil
        }
    }

    private func download(_ track: Track) async {
        let id = track.id
        for _ in 0..<3 {
            guard !Task.isCancelled, activeIntent?.id == id else { return }
            let notified = replacementRevisions[id]
            // The server treats revision as a cache key. Confirm the applied version
            // on both sides of the transfer before recording a revision.
            let before = await observedRevision(id)
            if Task.isCancelled { return }
            let file: URL?
            var usedCache = false
            if before == nil, notified == nil, let cached = prefetched[id],
               FileManager.default.fileExists(atPath: cached.path) {
                let dest = savedDir.appendingPathComponent("\(id)-\(UUID().uuidString).\(cached.pathExtension)")
                if (try? FileManager.default.copyItem(at: cached, to: dest)) != nil { file = dest; usedCache = true }
                else { file = await fetchAudio(track, into: savedDir) }
            } else {
                file = await fetchAudio(track, into: savedDir, revision: before ?? notified)
            }
            guard let file else {
                if activeIntent?.auto == false, !Task.isCancelled { AppToast.show("Не удалось сохранить «\(track.displayTitle)»") }
                return
            }
            let after = usedCache ? nil : await observedRevision(id)
            guard !Task.isCancelled, let intent = activeIntent, intent.id == id else {
                try? FileManager.default.removeItem(at: file)
                return
            }
            if replacementRevisions[id] != notified || (after != nil && after != before) {
                try? FileManager.default.removeItem(at: file)
                continue
            }
            guard install(track, file: file, auto: intent.auto, revision: before == after ? before : nil) else {
                AppToast.show("Не удалось сохранить «\(track.displayTitle)»")
                return
            }
            if let cached = prefetched.removeValue(forKey: id) { try? FileManager.default.removeItem(at: cached) }
            if !intent.auto { AppToast.show("Сохранено: «\(track.displayTitle)»") }
            await fetchArtwork(id)
            return
        }
        if activeIntent?.auto == false { AppToast.show("Версия трека меняется. Повтори сохранение") }
    }

    func waitForSaves() async { await worker?.value }

    @discardableResult
    func install(_ track: Track, file: URL, auto: Bool, revision: String?, savedAt: Date = Date()) -> Bool {
        let old = saved[track.id]
        let bytes = (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        guard file.deletingLastPathComponent().standardizedFileURL.path == savedDir.standardizedFileURL.path,
              old?.file != file.lastPathComponent else { return false }
        let record = SavedTrack(id: track.id, artist: track.artist, title: track.title, album: track.album,
                                duration: track.duration, file: file.lastPathComponent, bytes: Int64(bytes),
                                savedAt: savedAt, auto: auto, replacementRevision: revision)
        var next = saved
        next[track.id] = record
        guard bytes > 0, commit(next) else {
            try? FileManager.default.removeItem(at: file)
            return false
        }
        if let old { try? FileManager.default.removeItem(at: savedDir.appendingPathComponent(old.file)) }
        if let revision { artworkRevisions[track.id] = revision }
        return true
    }

    private func fetchArtwork(_ id: Int) async {
        guard let api, let url = api.artworkURL(trackId: id, width: 640, revision: artworkRevisions[id]),
              let file = saved[id]?.file,
              let data = try? await api.data(from: url), !Task.isCancelled, saved[id]?.file == file else { return }
        if (try? data.write(to: savedDir.appendingPathComponent("\(id).jpg"), options: .atomic)) != nil {
            Self.thumbs.removeAllObjects()
        }
        objectWillChange.send()
    }

    // MARK: Prefetch

    /// Downloads upcoming tracks so the next one plays even if the connection drops.
    func prefetch(_ tracks: [Track], keeping currentID: Int?) {
        prefetchProtected = Set(tracks.map(\.id))
        if let currentID { prefetchProtected.insert(currentID) }
        for track in tracks where playableURL(track.id) == nil && !prefetching.contains(track.id) {
            prefetching.insert(track.id)
            let revision = replacementRevisions[track.id]
            Task(priority: .utility) { [weak self] in
                guard let self else { return }
                if let file = await self.fetchAudio(track, into: self.prefetchDir, revision: revision) {
                    if self.replacementRevisions[track.id] == revision {
                        self.prefetched[track.id] = file
                        self.trimPrefetch(keeping: self.prefetchProtected)
                    } else {
                        try? FileManager.default.removeItem(at: file)
                    }
                }
                self.prefetching.remove(track.id)
            }
        }
    }

    private func trimPrefetch(keeping: Set<Int>) {
        guard prefetched.count > prefetchLimit else { return }
        let fm = FileManager.default
        let byAge = prefetched.sorted { a, b in
            let da = (try? fm.attributesOfItem(atPath: a.value.path)[.modificationDate] as? Date) ?? .distantPast
            let db = (try? fm.attributesOfItem(atPath: b.value.path)[.modificationDate] as? Date) ?? .distantPast
            return da < db
        }
        for (id, url) in byAge where prefetched.count > prefetchLimit && !keeping.contains(id) {
            try? fm.removeItem(at: url)
            prefetched[id] = nil
        }
    }

    // MARK: Network

    /// Downloads the track's stream into `dir` as "<id>.<ext>"; the extension comes from
    /// the response type, because AVPlayer recognises local files by it.
    private func fetchAudio(_ track: Track, into dir: URL, revision: String? = nil) async -> URL? {
        if let testTransfer { return await testTransfer(track, dir, revision) }
        guard let api, let stream = api.streamURL(for: track) else { return nil }
        var url = stream
        if let revision, var components = URLComponents(url: stream, resolvingAgainstBaseURL: false) {
            components.queryItems = (components.queryItems ?? []) + [.init(name: "revision", value: revision)]
            url = components.url ?? stream
        }
        do {
            let (tmp, resp) = try await api.download(from: url, timeout: 60)
            defer { try? FileManager.default.removeItem(at: tmp) }
            guard !Task.isCancelled, let http = resp as? HTTPURLResponse, http.statusCode == 200,
                  let bytes = try tmp.resourceValues(forKeys: [.fileSizeKey]).fileSize, bytes > 0 else { return nil }
            let mime = http.mimeType?.lowercased()
            guard mime?.hasPrefix("text/") != true, mime != "application/json" else { return nil }
            let handle = try FileHandle(forReadingFrom: tmp)
            let prefix = try handle.read(upToCount: 12) ?? Data()
            try handle.close()
            let ext = Self.fileExtension(mime: http.mimeType, url: url, prefix: prefix)
            let filename = dir == savedDir ? "\(track.id)-\(UUID().uuidString)" : String(track.id)
            let dest = dir.appendingPathComponent("\(filename).\(ext)")
            try? FileManager.default.removeItem(at: dest)
            try FileManager.default.moveItem(at: tmp, to: dest)
            return dest
        } catch {
            return nil
        }
    }

    nonisolated static func fileExtension(mime: String?, url: URL, prefix: Data = Data()) -> String {
        if prefix.count >= 8, prefix.dropFirst(4).prefix(4).elementsEqual("ftyp".utf8) { return "m4a" }
        if prefix.count >= 7, prefix.first == 0xff, let second = prefix.dropFirst().first,
           second & 0xf6 == 0xf0 { return "aac" }
        switch (mime ?? "").lowercased() {
        case "audio/mpeg", "audio/mp3": return "mp3"
        case "audio/mp4", "audio/m4a", "audio/x-m4a", "audio/aac", "audio/aacp": return "m4a"
        case "audio/flac", "audio/x-flac": return "flac"
        case "audio/ogg", "application/ogg", "audio/opus": return "ogg"
        case "audio/wav", "audio/x-wav", "audio/wave": return "wav"
        default:
            let ext = url.pathExtension.lowercased()
            return ext.isEmpty ? "m4a" : ext
        }
    }

    // MARK: Index

    private var indexURL: URL { savedDir.appendingPathComponent("index.json") }

    private func loadIndex() {
        guard let data = try? Data(contentsOf: indexURL),
              let list = try? JSONDecoder().decode([SavedTrack].self, from: data) else { return }
        let fm = FileManager.default
        for record in list where !record.file.isEmpty &&
            URL(fileURLWithPath: record.file).lastPathComponent == record.file &&
            record.file != "." && record.file != ".." &&
            fm.fileExists(atPath: savedDir.appendingPathComponent(record.file).path) {
            saved[record.id] = record
        }
    }

    private func commit(_ next: [Int: SavedTrack]) -> Bool {
        do {
            try persist(JSONEncoder().encode(Array(next.values)), indexURL)
            saved = next
            return true
        } catch {
            return false
        }
    }
}

/// Lets non-view code (the store, the player) raise a toast without holding AppState.
@MainActor
enum AppToast {
    static weak var app: AppState?
    static func show(_ text: String) { app?.show(text) }
}

func formatBytes(_ bytes: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
}

func tracksWord(_ n: Int) -> String {
    RussianCount.tracks(n)
}
