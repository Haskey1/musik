import SwiftUI

struct ArtistDetailView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @EnvironmentObject var app: AppState
    @EnvironmentObject var player: PlayerController
    let artist: String

    @ObservedObject private var photos = ArtistPhotos.shared
    @State private var tracks: [Track] = []
    @State private var albums: [AlbumItem] = []
    @State private var similar: [ArtistItem] = []
    @State private var loaded = false
    @State private var loadIssue: LoadIssue?
    @State private var tint = Theme.surfaceHigh
    @State private var collapsed = false
    @ScaledMetric(relativeTo: .title) private var photoHeight: CGFloat = 470
    @State private var refreshRequested = false
    @State private var loading = false

    private var photo: URL? { photos.fullURL(for: artist, api: app.api) }

    var body: some View {
        Group {
            if photo == nil {
                artistScroll.refreshable { await load() }
            } else if #available(iOS 26.0, *) {
                artistScroll.scrollEdgeEffectHidden(true, for: .top)
            } else {
                artistScroll
            }
        }
        .toolbar {
            if let url = app.shareURL(artist: artist) {
                ToolbarItem(placement: .navigationBarTrailing) {
                    SwiftUI.ShareLink(item: url) { Image(systemName: "square.and.arrow.up") }
                }
            }
        }
        .navigationTitle(photo == nil || collapsed ? artist : "")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(photo == nil ? .automatic : (collapsed ? .visible : .hidden), for: .navigationBar)
        .task(id: refreshRequested) {
            guard !loaded || refreshRequested else { return }
            await load()
            if !Task.isCancelled { refreshRequested = false }
        }
    }

    private var artistScroll: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                if let photo {
                    ArtistHero(
                        artist: artist,
                        photo: photo,
                        subtitle: loaded ? "\(tracks.count) \(tracksWord(tracks.count))" : " ",
                        isFavorite: app.favoriteArtists.contains(artist),
                        onPlay: { player.playCatalog(artist: artist, tracks: tracks) },
                        onRadio: radioAction,
                        onFavorite: { Task { await app.toggleFavoriteArtist(artist) } },
                        onRefresh: { if !loading { refreshRequested = true } },
                        photoHeight: photoHeight,
                        tint: $tint,
                        collapsed: $collapsed
                    )
                } else {
                    DetailHeader(
                        coverTrackId: tracks.first?.id,
                        artist: artist,
                        title: artist,
                        subtitle: "\(tracks.count) \(tracksWord(tracks.count))",
                        round: true,
                        isFavorite: app.favoriteArtists.contains(artist),
                        onPlay: { player.playCatalog(artist: artist, tracks: tracks) },
                        onRadio: radioAction,
                        onFavorite: { Task { await app.toggleFavoriteArtist(artist) } }
                    )
                }

                if let loadIssue {
                    Button(loadIssue.message + " · Повторить") { Task { await load() } }.padding(.horizontal, 16)
                }

                if albums.count > 1 {
                    Shelf(title: "Альбомы") {
                        ForEach(albums) { album in AlbumCard(album: album) }
                    }
                }

                TrackList(tracks: tracks, loaded: loaded, showEmpty: loadIssue == nil) { t in
                    player.playCatalog(artist: artist, tracks: tracks, startTrackId: t.id)
                }

                if !similar.isEmpty {
                    Shelf(title: "Похожие артисты") { ForEach(similar) { ArtistCard(artist: $0) } }
                }
            }
            .padding(.bottom, 24)
            // the photo's colour under the header, fading into the usual background
            .background(alignment: .top) {
                if photo != nil {
                    VStack(spacing: 0) {
                        tint.frame(height: photoHeight)
                        LinearGradient(colors: [tint, tint.opacity(0)], startPoint: .top, endPoint: .bottom)
                            .frame(height: 520)
                    }
                    .allowsHitTesting(false)
                }
            }
        }
        .coordinateSpace(name: ArtistHero.coordinateSpace)
        .ignoresSafeArea(edges: photo != nil ? .top : [])
        .background(Theme.backdrop)
    }

    private func load() async {
        guard !loading else { return }
        loading = true
        defer { loading = false }
        let api = app.api
        async let t = loadResult { try await api.library(artist: artist) }
        async let s = loadResult { try await api.similarArtists(artist) }
        let catalog = await t
        guard !Task.isCancelled else { return }
        let initialLoad = !loaded
        if let value = try? catalog.get(),
           let updatedAlbums = await Self.changedAlbums(for: artist, tracks: value, previous: tracks) {
            guard !Task.isCancelled else { return }
            withAnimation(reduceMotion || !initialLoad ? nil : .easeOut(duration: 0.2)) {
                tracks = value
                if albums != updatedAlbums { albums = updatedAlbums }
            }
        }
        guard !Task.isCancelled else { return }
        if initialLoad { loaded = true }
        if let issue = catalog.loadIssue, issue != loadIssue { loadIssue = issue }
        let related = await s
        guard !Task.isCancelled else { return }
        if let value = try? related.get(), similar != value {
            withAnimation(reduceMotion || !initialLoad ? nil : .easeOut(duration: 0.2)) { similar = value }
        }
        let issue = catalog.loadIssue ?? related.loadIssue
        if loadIssue != issue { loadIssue = issue }
    }

    private var radioAction: (() -> Void)? {
        guard !tracks.isEmpty else { return nil }
        return { player.startRadio(anchor: .artist(artist)) }
    }

    // Keep catalog comparison and grouping off the main actor during a refresh.
    nonisolated static func changedAlbums(for artist: String, tracks: [Track],
                                          previous: [Track]) async -> [AlbumItem]? {
        guard tracks != previous else { return nil }
        var names: [String] = []
        var counts: [String: Int] = [:]
        var covers: [String: Int] = [:]
        for track in tracks {
            guard let name = track.album.nonEmpty else { continue }
            if counts[name] == nil {
                names.append(name)
                covers[name] = track.id
            }
            counts[name, default: 0] += 1
        }
        return names.map {
            AlbumItem(artist: artist, album: $0, tracks: counts[$0], coverTrackId: covers[$0])
        }
    }
}

struct AlbumDetailView: View {
    @EnvironmentObject var app: AppState
    @EnvironmentObject var player: PlayerController
    let artist: String?
    let album: String

    @State private var tracks: [Track] = []
    @State private var similar: [AlbumItem] = []
    @State private var loaded = false
    @State private var loadIssue: LoadIssue?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                if let loadIssue {
                    Button(loadIssue.message + " · Повторить") { Task { await load() } }.padding(.horizontal, 16)
                }
                DetailHeader(
                    coverTrackId: tracks.first?.id,
                    title: album,
                    subtitle: [artist ?? tracks.first?.artist ?? "", "\(tracks.count) \(tracksWord(tracks.count))"]
                        .filter { !$0.isEmpty }.joined(separator: " · "),
                    round: false,
                    isFavorite: app.favoriteAlbums.contains(albumKey(artist, album)),
                    onPlay: { player.playCatalog(artist: artist, album: album, tracks: tracks) },
                    onRadio: radioAction,
                    onFavorite: { Task { await app.toggleFavoriteAlbum(artist: artist, album: album) } }
                )

                if let name = artist.nonEmpty ?? tracks.first?.artist.nonEmpty {
                    NavigationLink(value: Route.artist(name)) {
                        Label(name, systemImage: "music.mic")
                    }
                    .buttonStyle(ChipButtonStyle())
                    .padding(.horizontal, 16)
                }

                TrackList(tracks: tracks, loaded: loaded, showEmpty: loadIssue == nil) { t in
                    player.playCatalog(artist: artist, album: album, tracks: tracks, startTrackId: t.id)
                }

                if !similar.isEmpty {
                    Shelf(title: "Похожие альбомы") { ForEach(similar) { AlbumCard(album: $0) } }
                }
            }
            .padding(.bottom, 24)
        }
        .background(Theme.backdrop)
        .toolbar {
            if let url = app.shareURL(artist: artist ?? tracks.first?.artist, album: album) {
                ToolbarItem(placement: .navigationBarTrailing) {
                    SwiftUI.ShareLink(item: url) { Image(systemName: "square.and.arrow.up") }
                }
            }
        }
        .navigationTitle(album)
        .navigationBarTitleDisplayMode(.inline)
        .task { if !loaded { await load() } }
        .refreshable { await load() }
    }

    private func load() async {
        let api = app.api
        async let t = loadResult { try await api.library(artist: artist, album: album) }
        async let s = loadResult { try await api.similarAlbums(artist: artist, album: album) }
        let (catalog, related) = await (t, s)
        guard !Task.isCancelled else { return }
        if let value = try? catalog.get() { tracks = value }
        if let value = try? related.get() { similar = value }
        loadIssue = catalog.loadIssue ?? related.loadIssue
        loaded = true
    }

    private var radioAction: (() -> Void)? {
        guard let first = tracks.first else { return nil }
        return { player.startRadio(anchor: .album(album, artist: artist.nonEmpty ?? first.artist.nonEmpty)) }
    }
}

private struct DetailHeader: View {
    let coverTrackId: Int?
    /// Set on an artist page: the artist's photo instead of a track cover.
    var artist: String? = nil
    let title: String
    let subtitle: String
    let round: Bool
    let isFavorite: Bool
    let onPlay: () -> Void
    let onRadio: (() -> Void)?
    let onFavorite: () -> Void

    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12)) : AnyLayout(HStackLayout(alignment: .bottom, spacing: 18))
            layout {
                Group {
                    if let artist {
                        ArtistAvatar(artist: artist, coverTrackId: coverTrackId, size: 640, cornerRadius: 38)
                    } else {
                        ArtworkView(trackId: coverTrackId, size: 640, fallback: title, cornerRadius: 18)
                    }
                }
                .frame(width: 160, height: 160)
                .shadow(color: .black.opacity(0.5), radius: 20, y: 10)
                VStack(alignment: .leading, spacing: 6) {
                    Text(round ? "АРТИСТ" : "АЛЬБОМ")
                        .font(.caption2.bold()).tracking(2).foregroundStyle(Theme.accentBright)
                    Text(title).font(.title2.weight(.bold)).fixedSize(horizontal: false, vertical: true)
                    Text(subtitle).font(.subheadline).foregroundStyle(Theme.muted)
                }
            }
            MoodLayout(spacing: 10) {
                Button(action: onPlay) { Label("Играть", systemImage: "play.fill") }
                    .buttonStyle(PrimaryButtonStyle())
                if let onRadio {
                    Button(action: onRadio) { Label("Радио", systemImage: "dot.radiowaves.left.and.right") }
                        .buttonStyle(ChipButtonStyle())
                }
                Button(action: onFavorite) {
                    Image(systemName: isFavorite ? "heart.fill" : "heart")
                }
                .buttonStyle(ChipButtonStyle(active: isFavorite))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .warmCard(radius: 28, padding: 18)
        .padding(.horizontal, 16)
        .padding(.top, 12)
    }
}

private struct TrackList: View {
    let tracks: [Track]
    let loaded: Bool
    var showEmpty = true
    let onTap: (Track) -> Void

    var body: some View {
        LazyVStack(spacing: 14) {
            if !loaded {
                ProgressView()
            } else if tracks.isEmpty && showEmpty {
                EmptyHint(text: "Треков не найдено")
            }
            ForEach(tracks) { t in
                TrackRow(track: t) { onTap(t) }
            }
        }
        .padding(.horizontal, 16)
    }
}
