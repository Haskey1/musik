import SwiftUI

struct LibraryView: View {
    enum Segment: String, CaseIterable, Identifiable {
        case tracks = "Треки"
        case artists = "Артисты"
        case albums = "Альбомы"
        case favorites = "Любимое"
        case all = "Обзор"
        var id: String { rawValue }
    }

    @EnvironmentObject var app: AppState
    @EnvironmentObject var player: PlayerController

    @EnvironmentObject var offline: OfflineStore
    @Environment(\.dynamicTypeSize) private var typeSize
    let openDownloads: () -> Void
    @State private var searching = false
    @FocusState private var focused: Bool
    @State private var segment: Segment = .tracks
    @State private var query = ""
    @State private var tracks: [Track] = []
    @State private var artists: [ArtistItem] = []
    @State private var albums: [AlbumItem] = []
    @State private var favorites = FavoritesResponse()
    @State private var loaded = false
    @State private var loadFailed = false

    var body: some View {
        List {
            Section {
                header.collectionHeaderRow()
            }
            if loadFailed {
                Button("Не удалось загрузить библиотеку. Повторить") { Task { await load() } }
                    .collectionRow()
            } else if !loaded {
                ProgressView().frame(maxWidth: .infinity).collectionRow()
            }

            switch segment {
            case .all: allSection
            case .tracks: tracksSection
            case .artists: artistsSection
            case .albums: albumsSection
            case .favorites: favoritesSection
            }
        }
        .listStyle(.insetGrouped)
        .resetScrollOnReselect(tab: 1)
        .collectionScreen("Библиотека", root: true)
        .scrollDismissesKeyboard(.interactively)
        .refreshable { await load() }
        .task { if !loaded { await load() } }
        .onChange(of: app.homeRevision) { _ in Task { await loadFavorites() } }
        .onChange(of: app.offlineLaunch) { offline in if !offline { Task { await load() } } }
    }

    private var catalogTitle: String {
        if loaded { return "\(tracks.count) \(tracksWord(tracks.count))" }
        return loadFailed ? "Нет данных" : "Загрузка…"
    }

    private var header: some View {
        VStack(spacing: 10) {
            CollectionHeader(title: "Библиотека") {
                Button {
                    searching.toggle()
                    if !searching { query = "" }
                } label: {
                    Image(systemName: searching ? "xmark" : "magnifyingglass").frame(width: 44, height: 44)
                }
                .accessibilityLabel(searching ? "Закрыть поиск" : "Найти в библиотеке")
            }
            if searching {
                TextField("Найти в библиотеке", text: $query)
                    .focused($focused)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .submitLabel(.search)
                    .padding(12)
                    .collectionPanel()
                    .onAppear { focused = true }
            } else {
                Button { segment = .all } label: {
                    CollectionHero(icon: "music.note.list", label: "В коллекции",
                                   title: catalogTitle,
                                   detail: "Артисты · \(artists.count)     Альбомы · \(albums.count)", linked: true)
                }
                let layout = typeSize.isAccessibilitySize
                    ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 8))
                layout {
                    Button { segment = .favorites } label: {
                        let count = favorites.tracks?.count ?? 0
                        CollectionShortcut(icon: "heart", title: "Любимое", subtitle: "\(count) \(tracksWord(count))")
                    }
                    Button(action: openDownloads) {
                        let count = offline.saved.count
                        CollectionShortcut(icon: "arrow.down.circle", title: "На устройстве",
                                           subtitle: "\(count) \(tracksWord(count))")
                    }
                }
            }
            ViewThatFits(in: .horizontal) {
                segments
                ScrollView(.horizontal, showsIndicators: false) { segments }
            }
            .padding(4)
            .background(Theme.surfaceHigh, in: RoundedRectangle(cornerRadius: 14))
        }
    }

    private var segments: some View {
        HStack(spacing: 0) {
            ForEach(Segment.allCases) { item in
                Button { segment = item } label: {
                    Text(item.rawValue)
                        .font(.caption.weight(.semibold))
                        .fixedSize()
                        .padding(.horizontal, 5)
                        .frame(maxWidth: .infinity, minHeight: 40)
                        .background(segment == item ? Color(hex: 0x62402A) : .clear,
                                    in: RoundedRectangle(cornerRadius: 10))
                        .contentShape(Rectangle())
                }
                .accessibilityAddTraits(segment == item ? .isSelected : [])
            }
        }
    }

    // MARK: Sections

    @ViewBuilder
    private var tracksSection: some View {
        let list = filteredTracks
        Section {
            ForEach(Array(list.enumerated()), id: \.element.id) { i, t in
                TrackRow(track: t) { playFromLibrary(list, at: i) }
                    .collectionTrackRow()
            }
        } header: {
            if !list.isEmpty {
                allHeader(query.isEmpty ? "Недавно добавлены" : "Найдено · \(list.count)")
            }
        }
        if loaded && list.isEmpty {
            EmptyHint(text: query.isEmpty ? "Треков нет" : "Ничего не найдено").collectionRow()
        }
    }

    @ViewBuilder
    private var artistsSection: some View {
        let found = artists.filter { matches($0.artist) }
        ForEach(found) { artistRow($0) }
        if loaded && found.isEmpty { EmptyHint(text: "Ничего не найдено").collectionRow() }
    }

    @ViewBuilder
    private var albumsSection: some View {
        let found = albums.filter { matches($0.album) || matches($0.artist ?? "") }
        ForEach(found) { albumRow($0) }
        if loaded && found.isEmpty { EmptyHint(text: "Ничего не найдено").collectionRow() }
    }

    /// «Все»: one search over artists, albums and tracks. Each block is a short preview
    /// with a button to the full list of that kind (the query stays in the search field).
    @ViewBuilder
    private var allSection: some View {
        let foundArtists = artists.filter { matches($0.artist) }
        let foundAlbums = albums.filter { matches($0.album) || matches($0.artist ?? "") }
        let foundTracks = filteredTracks
        let limit = query.trimmingCharacters(in: .whitespaces).isEmpty ? 5 : 8
        if !foundArtists.isEmpty {
            Section {
                ForEach(foundArtists.prefix(limit)) { artistRow($0) }
                showAll("Все артисты", count: foundArtists.count, shown: limit, segment: .artists)
            } header: { allHeader("Артисты") }
        }
        if !foundAlbums.isEmpty {
            Section {
                ForEach(foundAlbums.prefix(limit)) { albumRow($0) }
                showAll("Все альбомы", count: foundAlbums.count, shown: limit, segment: .albums)
            } header: { allHeader("Альбомы") }
        }
        if !foundTracks.isEmpty {
            Section {
                let shown = Array(foundTracks.prefix(limit * 2))
                ForEach(Array(shown.enumerated()), id: \.element.id) { i, t in
                    TrackRow(track: t) { playFromLibrary(shown, at: i) }
                        .collectionTrackRow()
                }
                showAll("Все треки", count: foundTracks.count, shown: limit * 2, segment: .tracks)
            } header: { allHeader("Треки") }
        }
        if loaded && foundArtists.isEmpty && foundAlbums.isEmpty && foundTracks.isEmpty {
            EmptyHint(text: query.isEmpty ? "Библиотека пуста" : "Ничего не найдено").collectionRow()
        }
    }

    private func allHeader(_ title: String) -> some View {
        Text(title).font(.title3.weight(.bold)).foregroundStyle(Theme.cream).textCase(nil)
    }

    @ViewBuilder
    private func showAll(_ title: String, count: Int, shown: Int, segment target: Segment) -> some View {
        if count > shown {
            Button { segment = target } label: {
                HStack {
                    Text("\(title) · \(count)")
                    Spacer()
                    Image(systemName: "chevron.right").font(.caption.weight(.semibold))
                }
                .foregroundStyle(Theme.accent)
            }
            .collectionRow()
        }
    }

    private func artistRow(_ a: ArtistItem) -> some View { ArtistListRow(artist: a).collectionRow() }

    private func albumRow(_ a: AlbumItem) -> some View { AlbumListRow(album: a).collectionRow() }

    @ViewBuilder
    private var favoritesSection: some View {
        let favTracks = (favorites.tracks ?? []).map(\.asTrack).filter { matchesTrack($0) }
        Section("Песни") {
            ForEach(favTracks) { t in
                TrackRow(track: t) { player.playMix("favorites", startTrackId: t.id) }
                    .collectionTrackRow()
            }
            if favTracks.isEmpty {
                EmptyHint(text: query.isEmpty ? "Жми ♥ на треке" : "Ничего не найдено")
                    .collectionRow()
            }
        }
        Section("Артисты") {
            ForEach((favorites.artists ?? []).filter { matches($0.artist) }) { a in
                NavigationLink(a.artist, value: Route.artist(a.artist))
            }
        }
        .collectionRow()
        Section("Альбомы") {
            ForEach((favorites.albums ?? []).filter { matches($0.album) }) { a in
                NavigationLink(value: Route.album(artist: a.artist, album: a.album)) {
                    VStack(alignment: .leading) {
                        Text(a.album)
                        Text(a.artist ?? "").font(.caption).foregroundStyle(Theme.muted)
                    }
                }
            }
        }
        .collectionRow()
    }

    // MARK: Helpers

    private var filteredTracks: [Track] { query.isEmpty ? tracks : tracks.filter { matchesTrack($0) } }

    private func matches(_ s: String) -> Bool {
        let q = query.trimmingCharacters(in: .whitespaces)
        return q.isEmpty || s.localizedCaseInsensitiveContains(q)
    }

    private func matchesTrack(_ t: Track) -> Bool {
        matches(t.title ?? "") || matches(t.artist ?? "") || matches(t.album ?? "")
    }

    /// Plays the visible list from the tapped row, so playback continues through it.
    private func playFromLibrary(_ list: [Track], at index: Int) {
        let window = list[index..<min(list.count, index + 500)]
        player.play([
            "track_ids": window.map(\.id),
            "name": query.isEmpty ? "Библиотека" : "Поиск: \(query)",
        ])
    }

    /// Artists of a track list: each credited artist, by number of tracks; the cover is
    /// the first of their tracks that has artwork.
    static func groupArtists(_ tracks: [Track]) -> [ArtistItem] {
        var by: [String: ArtistItem] = [:]
        var hasArt: Set<String> = []
        for t in tracks {
            let names = (t.artists ?? []).compactMap { Optional($0).nonEmpty }
            for raw in names.isEmpty ? [t.artist.nonEmpty ?? "Unknown"] : names {
                let name = raw.trimmingCharacters(in: .whitespaces)
                let key = name.lowercased()
                var item = by[key] ?? ArtistItem(artist: name, tracks: 0, coverTrackId: t.id)
                item.tracks = (item.tracks ?? 0) + 1
                if t.artwork != nil, !hasArt.contains(key) {
                    item.coverTrackId = t.id
                    hasArt.insert(key)
                }
                by[key] = item
            }
        }
        return by.values.sorted {
            ($0.tracks ?? 0, $1.artist) > ($1.tracks ?? 0, $0.artist)
        }
    }

    private func load() async {
        let api = app.api
        async let t = try? api.library()
        async let ar = try? api.artists()
        async let al = try? api.albums()
        async let f = try? api.favorites()
        // The catalog endpoint returns ascending track IDs. Reverse once, keeping
        // the current order intact when a refresh fails.
        let catalog = await t
        loadFailed = catalog == nil
        if let catalog {
            // Derive covers in catalog order, as before. The radio index can omit artists.
            let grouped = Self.groupArtists(catalog)
            tracks = Array(catalog.reversed())
            artists = grouped.isEmpty ? (await ar ?? artists) : grouped
            loaded = true
        } else if artists.isEmpty {
            artists = await ar ?? artists
        }
        albums = await al ?? albums
        favorites = await f ?? favorites
    }

    private func loadFavorites() async {
        favorites = (try? await app.api.favorites()) ?? favorites
    }
}
