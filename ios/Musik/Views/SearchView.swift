import SwiftUI

/// Search from the home screen: one field over tracks, artists and albums at once.
/// Every word of the query has to be found (so «tuatara ссс» works in any order).
struct SearchView: View {
    @EnvironmentObject var app: AppState
    @EnvironmentObject var player: PlayerController
    @EnvironmentObject var offline: OfflineStore

    var savedOnly = false

    @State private var query = ""
    @State private var tracks: [Track] = []
    @State private var artists: [ArtistItem] = []
    @State private var albums: [AlbumItem] = []
    @State private var loaded = false
    @State private var expanded: Set<String> = []
    @State private var focusedOnce = false
    @FocusState private var focused: Bool

    private static let previewCount = 5

    @State private var issue: LoadIssue?
    @State private var revision = 0
    @State private var results = CatalogResults()
    @State private var applied: CatalogQuery?
    @State private var savedSource: [Track] = []
    @State private var savedRecords: [SavedTrack] = []
    @State private var savedRevision = 0
    private var request: CatalogQuery { CatalogQuery(text: query, revision: revision) }

    var body: some View {
        let key = request
        let words = CatalogFilter(query, mode: .words)
        let visible = key == applied ? results : CatalogResults()
        let foundTracks = visible.tracks
        let foundArtists = visible.artists
        let foundAlbums = visible.albums

        List {
            field
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)

            if let issue {
                Button(issue.message + " · Повторить") { Task { await load() } }.listRowBackground(Color.clear)
            }
            if (!loaded && !savedOnly && issue == nil) || (!words.isEmpty && applied != key) {
                ProgressView().frame(maxWidth: .infinity).listRowBackground(Color.clear)
            } else if words.isEmpty {
                EmptyHint(text: savedOnly ? "Ищи по сохранённым трекам" : "Ищи по трекам, артистам и альбомам сразу")
                    .listRowBackground(Color.clear)
            } else if issue == nil && foundArtists.isEmpty && foundAlbums.isEmpty && foundTracks.isEmpty {
                EmptyHint(text: "Ничего не найдено").listRowBackground(Color.clear)
            }

            if !foundArtists.isEmpty {
                Section {
                    ForEach(limited(foundArtists, "artists")) { ArtistListRow(artist: $0) }
                    more(foundArtists.count, key: "artists")
                } header: { header("Артисты") }
            }
            if !foundAlbums.isEmpty {
                Section {
                    ForEach(limited(foundAlbums, "albums")) { AlbumListRow(album: $0) }
                    more(foundAlbums.count, key: "albums")
                } header: { header("Альбомы") }
            }
            if !foundTracks.isEmpty {
                Section {
                    let shown = limited(foundTracks, "tracks")
                    ForEach(shown.indices, id: \.self) { i in
                        let t = shown[i]
                        if savedOnly {
                            TrackRow(track: t, showsFavoriteAtTrailingEdge: true) { play(foundTracks, at: i) }
                                .collectionTrackRow()
                        } else {
                            TrackRow(track: t) { play(shown, at: i) }
                                .listRowBackground(Color.clear)
                        }
                    }
                    more(foundTracks.count, key: "tracks")
                } header: { header("Треки") }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .scrollDismissesKeyboard(.interactively)
        .background {
            if savedOnly { CollectionStyle.backdrop }
            else { Theme.backdrop }
        }
        .navigationTitle("Поиск")
        .navigationBarHidden(false)
        .toolbarBackground(Theme.background, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .navigationBarTitleDisplayMode(.inline)
        .task { if !loaded { await load() } }
        .onReceive(offline.$saved) { saved in
            guard savedOnly else { return }
            savedRecords = Array(saved.values)
            savedRevision += 1
        }
        .task(id: savedRevision) {
            guard savedOnly else { return }
            let records = savedRecords
            let ordered = await CatalogFilter.background { records.sorted { $0.savedAt > $1.savedAt }.map(\.track) }
            guard !Task.isCancelled else { return }
            savedSource = ordered
            revision += 1
        }
        .task(id: key) { await update(key) }
        .task {
            guard !focusedOnce else { return }
            do { try await Task.sleep(for: .milliseconds(450)) } catch { return }
            guard !Task.isCancelled else { return }
            focusedOnce = true
            focused = true
        }
        .onChange(of: query) { _ in expanded = [] }
    }

    // MARK: Parts

    private var field: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(Theme.muted)
            TextField(savedOnly ? "Сохранённые треки" : "Треки, артисты, альбомы", text: $query)
                .focused($focused)
                .submitLabel(.search)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
            if !query.isEmpty {
                Button { query = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.muted).tapTarget()
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Очистить")
            }
        }
        .padding(.horizontal, 12)
        .frame(minHeight: 44)
        .background(Theme.surfaceHigh, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func header(_ title: String) -> some View {
        Text(title).font(.title3.weight(.bold)).foregroundStyle(Color.primary).textCase(nil)
    }

    private func limited<T>(_ list: [T], _ key: String) -> [T] {
        expanded.contains(key) ? list : Array(list.prefix(key == "tracks" ? Self.previewCount * 2 : Self.previewCount))
    }

    @ViewBuilder
    private func more(_ count: Int, key: String) -> some View {
        let limit = key == "tracks" ? Self.previewCount * 2 : Self.previewCount
        if count > limit {
            Button {
                withAnimation { _ = expanded.insert(key) }
            } label: {
                HStack {
                    Text(expanded.contains(key) ? "Показаны все · \(count)" : "Показать все · \(count)")
                    Spacer()
                    if !expanded.contains(key) { Image(systemName: "chevron.down").font(.caption.weight(.semibold)) }
                }
                .foregroundStyle(Theme.accent)
            }
            .disabled(expanded.contains(key))
            .listRowBackground(Color.clear)
        }
    }

    // MARK: Data

    private func play(_ list: [Track], at index: Int) {
        focused = false
        if savedOnly {
            player.playOffline(list, startAt: index)
            return
        }
        let window = list[index..<min(list.count, index + 500)]
        player.play(["track_ids": window.map(\.id), "name": "Поиск: \(query)"])
    }

    private func load() async {
        guard !savedOnly else { return }
        let api = app.api
        async let t = loadResult { try await api.library() }
        async let al = loadResult { try await api.albums() }
        let (catalog, albumList) = await (t, al)
        guard !Task.isCancelled else { return }
        if let list = try? catalog.get() {
            let grouped = await CatalogFilter.background { LibraryView.groupArtists(list) }
            guard !Task.isCancelled else { return }
            tracks = list
            artists = grouped
            loaded = true
        }
        if let list = try? albumList.get() { albums = list }
        issue = catalog.loadIssue ?? albumList.loadIssue
        revision += 1
    }

    private func update(_ key: CatalogQuery) async {
        if !key.text.isEmpty {
            do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
        }
        let (local, saved, catalog, artistList, albumList) = (savedOnly, savedSource, tracks, artists, albums)
        let value = await CatalogFilter.background {
            let filter = CatalogFilter(key.text, mode: .words)
            guard !filter.isEmpty else { return CatalogResults() }
            let source = local ? saved : catalog
            return CatalogResults(tracks: filter.tracks(source),
                                  artists: filter.filter(artistList) { [$0.artist] },
                                  albums: filter.filter(albumList) { [$0.album, $0.artist ?? ""] })
        }
        guard !Task.isCancelled, request.accepts(key) else { return }
        results = value
        applied = key
    }
}
