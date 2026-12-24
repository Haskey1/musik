import SwiftUI
import UIKit

/// Loads artwork with auth headers (AsyncImage cannot send a Bearer token).
/// Decoded images stay in memory; bytes are also kept by the URLSession disk cache,
/// which honours the server's long `Cache-Control`.
final class ImageLoader: @unchecked Sendable {
    static let shared = ImageLoader()

    private let cache = NSCache<NSString, UIImage>()
    private let lock = NSLock()
    private var generation = UUID()
    private var missing: [String: Date] = [:]
    private var inFlight: [String: Task<UIImage?, Never>] = [:]
    weak var api: APIClient?

    init() { cache.countLimit = 400 }

    private func key(_ url: URL, scope: String) -> String {
        "\(generation.uuidString)|\(scope)|\(url.absoluteString)"
    }

    func image(_ url: URL) async -> UIImage? {
        await result(for: url).image
    }

    // Resolving the scope can read Keychain and cookies. Keep it off the main
    // actor, even for memory hits, and use the same scope for the request.
    func result(for url: URL) async -> (image: UIImage?, cached: Bool) {
        guard !Task.isCancelled, let api else { return (nil, false) }
        let scope = api.artworkScope(url)
        if let hit = lock.withLock({ cache.object(forKey: key(url, scope: scope) as NSString) }) {
            return (Task.isCancelled ? nil : hit, true)
        }
        let loaded = await image(url, scope: scope) {
            let data = try await api.data(from: url)
            guard api.artworkScope(url) == scope else { throw CancellationError() }
            return data
        }
        return (loaded, false)
    }

    func image(_ url: URL, scope: String, fetch: @escaping @Sendable () async throws -> Data) async -> UIImage? {
        let task: Task<UIImage?, Never>? = lock.withLock {
            let key = key(url, scope: scope)
            let generation = self.generation
            if let hit = cache.object(forKey: key as NSString) { return Task { hit } }
            if let ongoing = inFlight[key] { return ongoing }
            if let until = missing[key], until > Date() { return nil }
            missing.removeValue(forKey: key)
            let task = Task.detached { [self] () -> UIImage? in
                var image: UIImage?
                var notFound = false
                do {
                    if let raw = UIImage(data: try await fetch()) {
                        image = raw.preparingForDisplay() ?? raw
                    }
                } catch let error as APIError { notFound = error.isNotFound }
                catch { }
                return lock.withLock {
                    guard self.generation == generation else { return nil }
                    inFlight[key] = nil
                    if let image { cache.setObject(image, forKey: key as NSString) }
                    if notFound {
                        if missing.count >= 400 { missing = missing.filter { $0.value > Date() } }
                        if missing.count >= 400 { missing.removeAll() }
                        missing[key] = Date().addingTimeInterval(120)
                    }
                    return image
                }
            }
            inFlight[key] = task
            return task
        }
        let result = await task?.value
        return Task.isCancelled ? nil : result
    }

    func clear() {
        lock.withLock {
            generation = UUID()
            inFlight.values.forEach { $0.cancel() }
            inFlight.removeAll()
            cache.removeAllObjects()
            missing.removeAll()
        }
    }
}

/// Square cover for a track id. Sizes follow the server buckets: 96 / 256 / 640.
/// With `photo` (an artist's photo, see ArtistAvatar), that picture is shown and the
/// track cover only when it cannot be loaded.
struct ArtworkView: View {
    let trackId: Int?
    var size: Int = 256
    var fallback: String = "♪"
    var cornerRadius: CGFloat = 10
    var photo: URL? = nil
    var alternate: URL? = nil
    var preview: UIImage? = nil
    var onLoaded: (@MainActor (UIImage, LoadKey) async -> Void)? = nil

    @EnvironmentObject private var app: AppState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var artworkVersions: [Int: String] = [:]
    private var revision: String? { trackId.flatMap { artworkVersions[$0] } }
    @State private var image: UIImage?

    var body: some View {
        let key = LoadKey(trackId: trackId, size: size, server: app.settings.baseURL,
                          photo: photo, alternate: alternate, revision: revision)
        // A square frame first, the picture laid over it and clipped: a wide or tall
        // cover (some files carry a whole collage) fills the square instead of
        // stretching the row and spilling over the text next to it.
        Color.clear
            .aspectRatio(1, contentMode: .fit)
            .overlay { content }
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .onReceive(OfflineStore.shared.$artworkRevisions) { versions in
                artworkVersions = versions
            }
            .task(id: key) {
                await load()
                guard !Task.isCancelled, let image, let onLoaded else { return }
                await onLoaded(image, key)
            }
    }

    struct LoadKey: Hashable {
        let trackId: Int?
        let size: Int
        let server: String
        let photo: URL?
        let alternate: URL?
        var revision: String? = nil

        func matchesPlayer(track: Int, server: String, revision: String?) -> Bool {
            trackId == track && self.server == server && self.revision == revision && photo == nil && alternate == nil
        }
    }

    @ViewBuilder
    private var content: some View {
        ZStack {
            if let image = image ?? preview {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
                    .clipped()
                    .transition(.opacity)
            } else {
                LinearGradient(colors: Theme.placeholder(for: trackId ?? 0),
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                Text(fallback.prefix(1).uppercased())
                    .font(.system(size: CGFloat(size) / 4, weight: .bold, design: .rounded))
                    .foregroundStyle(.white.opacity(0.55))
                    .minimumScaleFactor(0.2)
                    .padding(6)
            }
        }
    }

    @MainActor private func load() async {
        image = nil
        if let photo {
            let result = await ImageLoader.shared.result(for: photo)
            guard !Task.isCancelled else { return }
            if let loaded = result.image {
                withAnimation(reduceMotion || result.cached ? nil : .easeOut(duration: 0.25)) { image = loaded }
                return
            }
        }
        guard let trackId else { return }
        if revision == nil, OfflineStore.shared.isSaved(trackId),
           let local = await OfflineStore.savedArtwork(trackId, size: size), !Task.isCancelled {
            image = local
            return
        }
        guard !Task.isCancelled else { return }
        guard let url = ImageLoader.shared.api?.artworkURL(trackId: trackId, width: size, revision: revision) else {
            let local = await OfflineStore.savedArtwork(trackId, size: size)
            if !Task.isCancelled { image = local }
            return
        }
        let result = await ImageLoader.shared.result(for: url)
        guard !Task.isCancelled else { return }
        var loaded = result.image
        if loaded == nil, !Task.isCancelled, revision != nil {
            loaded = await OfflineStore.savedArtwork(trackId, size: size)
        }
        if loaded == nil, !Task.isCancelled, let alternate {
            loaded = await ImageLoader.shared.image(alternate)
        }
        guard !Task.isCancelled else { return }
        withAnimation(reduceMotion || result.cached ? nil : .easeOut(duration: 0.25)) { image = loaded }
    }
}
