import Foundation
import UIKit

/// A track kept on the phone for listening without a connection.
struct SavedTrack: Codable, Identifiable, Hashable {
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
    @Published var autoSaveFavorites: Bool {
        didSet { UserDefaults.standard.set(autoSaveFavorites, forKey: "autoSaveFavorites") }
    }

    weak var api: APIClient?

    private let savedDir: URL
    private let prefetchDir: URL
    private var prefetched: [Int: URL] = [:]
    private var prefetching: Set<Int> = []
    private var prefetchProtected: Set<Int> = []
    private var replacementRevisions: [Int: String] = [:]
    private var refreshingReplacements: Set<Int> = []
    private var pending: [(track: Track, auto: Bool)] = []
    private var worker: Task<Void, Never>?
    private let prefetchLimit = 8

    private init() {
        let fm = FileManager.default
        let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let caches = fm.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        savedDir = support.appendingPathComponent("Offline", isDirectory: true)
        prefetchDir = caches.appendingPathComponent("Prefetch", isDirectory: true)
        try? fm.createDirectory(at: savedDir, withIntermediateDirectories: true)
        try? fm.createDirectory(at: prefetchDir, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var dir = savedDir
        try? dir.setResourceValues(values)

        autoSaveFavorites = UserDefaults.standard.object(forKey: "autoSaveFavorites") as? Bool ?? true
        loadIndex()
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
        if var s = saved[track.id] {
            if !auto && s.auto {  // an explicit save keeps the file even after an unlike
                s.auto = false
                saved[track.id] = s
                writeIndex()
            }
            return
        }
        guard !downloading.contains(track.id), !pending.contains(where: { $0.track.id == track.id }) else { return }
        pending.append((track, auto))
        runQueue()
    }

    func remove(_ id: Int) {
        guard let s = saved.removeValue(forKey: id) else { return }
        try? FileManager.default.removeItem(at: savedDir.appendingPathComponent(s.file))
        try? FileManager.default.removeItem(at: savedDir.appendingPathComponent("\(id).jpg"))
        Self.thumbs.removeAllObjects()
        writeIndex()
    }

    func removeAll() {
        for id in Array(saved.keys) { remove(id) }
    }

    /// Liked tracks follow the like: saved when liked, removed when unliked
    /// (only if they were saved because of the like, not by hand).
    func favoriteChanged(_ track: Track, favorited: Bool) {
        guard autoSaveFavorites else { return }
        if favorited {
            save(track, auto: true)
        } else if saved[track.id]?.auto == true {
            remove(track.id)
        }
    }

    /// Brings saved likes in line with the server's list of favorites.
    func syncFavorites(_ tracks: [Track]) {
        guard autoSaveFavorites else { return }
        let ids = Set(tracks.map(\.id))
        for t in tracks where saved[t.id] == nil { save(t, auto: true) }
        for s in saved.values where s.auto && !ids.contains(s.id) { remove(s.id) }
    }

    /// Keep a user's saved copy playable until the replacement finishes downloading.
    func refreshReplacedTrack(_ id: Int, duration: Double, revision: String) {
        guard !revision.isEmpty else { return }
        if replacementRevisions[id] != revision {
            replacementRevisions[id] = revision
            if let cached = prefetched.removeValue(forKey: id) {
                try? FileManager.default.removeItem(at: cached)
            }
        }
        guard let old = saved[id], old.replacementRevision != revision,
              refreshingReplacements.insert(id).inserted else { return }
        Task { [weak self] in
            guard let self else { return }
            defer { self.refreshingReplacements.remove(id) }
            guard let file = await self.fetchAudio(old.track, into: self.savedDir, revision: revision) else { return }
            guard var current = self.saved[id], current.file == old.file,
                  self.replacementRevisions[id] == revision else {
                try? FileManager.default.removeItem(at: file)
                return
            }
            current.file = file.lastPathComponent
            current.duration = duration
            current.bytes = (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int64) ?? 0
            current.replacementRevision = revision
            let previous = self.saved[id]
            self.saved[id] = current
            guard self.writeIndex() else {
                self.saved[id] = previous
                try? FileManager.default.removeItem(at: file)
                return
            }
            try? FileManager.default.removeItem(at: self.savedDir.appendingPathComponent(old.file))
        }
    }

    private func runQueue() {
        guard worker == nil else { return }
        worker = Task { [weak self] in
            while let self, !self.pending.isEmpty {
                let job = self.pending.removeFirst()
                self.downloading.insert(job.track.id)
                await self.download(job.track, auto: job.auto)
                self.downloading.remove(job.track.id)
            }
            self?.worker = nil
        }
    }

    private func download(_ track: Track, auto: Bool) async {
        // Already fetched ahead for playback: keep that file instead of downloading again.
        if let cached = prefetched[track.id], FileManager.default.fileExists(atPath: cached.path) {
            let dest = savedDir.appendingPathComponent(cached.lastPathComponent)
            try? FileManager.default.removeItem(at: dest)
            if (try? FileManager.default.moveItem(at: cached, to: dest)) != nil {
                prefetched[track.id] = nil
                await finishSave(track, file: dest, auto: auto)
                return
            }
        }
        guard let file = await fetchAudio(track, into: savedDir, revision: replacementRevisions[track.id]) else {
            if !auto { AppToast.show("Не удалось сохранить «\(track.displayTitle)»") }
            return
        }
        await finishSave(track, file: file, auto: auto)
    }

    private func finishSave(_ track: Track, file: URL, auto: Bool) async {
        let bytes = (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int64) ?? 0
        saved[track.id] = SavedTrack(id: track.id, artist: track.artist, title: track.title, album: track.album,
                                     duration: track.duration, file: file.lastPathComponent,
                                     bytes: bytes, savedAt: Date(), auto: auto)
        writeIndex()
        if !auto { AppToast.show("Сохранено: «\(track.displayTitle)»") }
        await fetchArtwork(track.id)
    }

    private func fetchArtwork(_ id: Int) async {
        guard let api, let url = api.artworkURL(trackId: id, width: 640),
              let data = try? await api.data(from: url) else { return }
        try? data.write(to: savedDir.appendingPathComponent("\(id).jpg"))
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
        guard let api, let stream = api.streamURL(for: track) else { return nil }
        var url = stream
        if let revision, var components = URLComponents(url: stream, resolvingAgainstBaseURL: false) {
            components.queryItems = (components.queryItems ?? []) + [.init(name: "revision", value: revision)]
            url = components.url ?? stream
        }
        do {
            let (tmp, resp) = try await api.download(from: url, timeout: 60)
            defer { try? FileManager.default.removeItem(at: tmp) }
            guard let http = resp as? HTTPURLResponse, http.statusCode == 200,
                  let bytes = try tmp.resourceValues(forKeys: [.fileSizeKey]).fileSize, bytes > 0 else { return nil }
            let mime = http.mimeType?.lowercased()
            guard mime?.hasPrefix("text/") != true, mime != "application/json" else { return nil }
            let ext = Self.fileExtension(mime: http.mimeType, url: url)
            let filename = revision != nil && dir == savedDir ? "\(track.id)-\(UUID().uuidString)" : String(track.id)
            let dest = dir.appendingPathComponent("\(filename).\(ext)")
            try? FileManager.default.removeItem(at: dest)
            try FileManager.default.moveItem(at: tmp, to: dest)
            return dest
        } catch {
            return nil
        }
    }

    nonisolated static func fileExtension(mime: String?, url: URL) -> String {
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
        saved = Dictionary(uniqueKeysWithValues: list
            .filter { fm.fileExists(atPath: savedDir.appendingPathComponent($0.file).path) }
            .map { ($0.id, $0) })
    }

    @discardableResult
    private func writeIndex() -> Bool {
        do {
            let data = try JSONEncoder().encode(Array(saved.values))
            try data.write(to: indexURL, options: .atomic)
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
    let m10 = n % 10, m100 = n % 100
    if m10 == 1 && m100 != 11 { return "трек" }
    if (2...4).contains(m10) && !(12...14).contains(m100) { return "трека" }
    return "треков"
}
