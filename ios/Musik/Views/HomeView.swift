import SwiftUI
import UIKit

struct HomeView: View {
    @State private var sharing: Track?
    @EnvironmentObject var app: AppState
    @EnvironmentObject var player: PlayerController
    @ObservedObject private var artistPhotos = ArtistPhotos.shared
    let animateRadio: Bool
    let radioBackdrop: RadioBackdropPresentation

    @State private var mixes: [Mix] = []
    @State private var favorites = FavoritesResponse()
    @State private var recs = RecommendResponse()
    @State private var newTips: [DiscoverTip] = []
    @State private var oldTips: [DiscoverTip] = []
    @State private var artists: [ArtistItem] = []
    @State private var albums: [AlbumItem] = []
    @State private var tracks: [Track] = []
    @State private var maturity: String?
    @State private var loaded = false
    @State private var loadIssue: LoadIssue?
    @State private var loadingHome = false
    @State private var refreshingMixes = false
    @State private var recapAvailability: RecapAvailability?
    @State private var showRecap = false
    @StateObject private var morning = MorningStore()
    @Environment(\.scenePhase) private var phase

    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                header
                if let loadIssue {
                    Button(loadIssue.message + " · Повторить") { Task { await load() } }
                }
                if !loaded && loadIssue == nil {
                    ProgressView().frame(maxWidth: .infinity).padding(.top, 40)
                }
                shelves
            }
            .padding(.bottom, 24)
        }
        .scrollContentBackground(.hidden)
        .background(CollectionStyle.backdrop)
        // Keep scrolling labels clear of the clock, even when the pager is off screen.
        .overlay {
            GeometryReader { proxy in
                let top = proxy.safeAreaInsets.top
                if top > 0 {
                    LinearGradient(stops: [
                        .init(color: Theme.background, location: 0.72),
                        .init(color: .clear, location: 1)
                    ], startPoint: .top, endPoint: .bottom)
                    .frame(height: top + 8)
                    .offset(y: -top)
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
        .resetScrollOnReselect(tab: 0)
        .sheet(item: $sharing) { TrackShareView(track: $0) }
        .refreshable {
            await morning.refresh(app.api)
            await loadRecapAvailability()
            await app.refreshArtistPhotos(force: true)
            await load()
        }
        .task { if !loaded { await load() } }
        .task(id: phase == .active && !app.offlineLaunch) {
            guard phase == .active, !app.offlineLaunch else { return }
            while !Task.isCancelled {
                await morning.refresh(app.api)
                try? await Task.sleep(nanoseconds: 300_000_000_000)
            }
        }
        .onChange(of: app.homeRevision) { _ in Task { await loadFavorites() } }
        // the app was opened without a connection: fill the screen once the server is back
        .onChange(of: app.offlineLaunch) { offline in if !offline { Task { await load() } } }
        .task(id: app.offlineLaunch) { await loadRecapAvailability() }
        .fullScreenCover(isPresented: $showRecap, onDismiss: {
            Task { await loadRecapAvailability() }
        }) { YearRecapView() }
        .navigationBarHidden(true)
    }

    // MARK: Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 14) {
            let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10)) : AnyLayout(HStackLayout(alignment: .center))
            layout {
                HStack(spacing: 12) {
                    Image(systemName: "music.note")
                        .font(.title2.bold())
                        .foregroundStyle(Theme.accentBright)
                        .frame(width: 48, height: 48)
                        .background(Theme.surfaceHigh, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    Text("musik").font(.display(32))
                    Rectangle()
                        .fill(Theme.cream.opacity(0.24))
                        .frame(width: 1, height: 30)
                    Text(greeting)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(Theme.muted)
                }
                Spacer()
                NavigationLink(value: Route.search) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(Theme.playerLabel)
                        .frame(width: 44, height: 44)
                        .background(Theme.playerLabel.opacity(0.12), in: Circle())
                        .overlay(Circle().stroke(Theme.cream.opacity(0.14)))
                }
                .accessibilityLabel("Поиск")
                .buttonStyle(.plain)
            }
            RadioCard(morning: morning, heroArtist: heroArtist, fallbackTrackId: heroTrackId,
                      animate: animateRadio && !showRecap && !reduceMotion, loaded: loaded, backdrop: radioBackdrop,
                      recapYear: recapAvailability?.available == true ? recapAvailability?.year : nil) {
                showRecap = true
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
    }

    private func loadRecapAvailability() async {
        guard !app.offlineLaunch else { recapAvailability = nil; return }
        recapAvailability = try? await app.api.get("/api/year-recap/availability")
    }

    private var greeting: String {
        let hour = Calendar.current.component(.hour, from: Date())
        if hour < 6 { return "Доброй ночи" }
        if hour < 12 { return "Доброе утро" }
        if hour < 18 { return "Добрый день" }
        return "Добрый вечер"
    }

    private var heroArtist: String? {
        if let current = player.current?.artist, artistPhotos.hasPhoto(for: current) { return current }
        if let favorite = favorites.artists?.first(where: { artistPhotos.hasPhoto(for: $0.artist) }) {
            return favorite.artist
        }
        return artists.first(where: { artistPhotos.hasPhoto(for: $0.artist) })?.artist
    }

    private var heroTrackId: Int? {
        player.current?.id ?? tracks.first?.id ?? newTips.first?.coverTrackId
    }

    // MARK: Shelves

    // Split into groups to stay well under the ViewBuilder child limit.
    @ViewBuilder
    private var shelves: some View {
        mixShelves
        favoriteShelves
        discoveryShelves
        catalogShelves
    }

    @ViewBuilder
    private var mixShelves: some View {
        let main = mixes.filter { !$0.isWeekday }
        let week = mixes.filter(\.isWeekday)
        if !main.isEmpty {
            Shelf(title: "Для тебя сегодня", trailing: AnyView(refreshMixesButton)) {
                ForEach(main) { mix in MixCard(mix: mix) { playMix(mix) } }
            }
        }
        if !week.isEmpty {
            Shelf(title: "Дни недели") {
                ForEach(week) { mix in MixCard(mix: mix) { playMix(mix) } }
            }
        }
        if loaded && loadIssue == nil && main.isEmpty && week.isEmpty && !app.offlineLaunch {
            Shelf(title: "Для тебя сегодня", subtitle: "Ещё не собрано", trailing: AnyView(refreshMixesButton)) {
                EmptyView()
            }
        }
    }

    /// Rebuilds the mixes only (the radio is not touched), so it sits with them.
    private var refreshMixesButton: some View {
        Button {
            Task { await refreshMixes() }
        } label: {
            HStack(spacing: 6) {
                if refreshingMixes {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: "arrow.clockwise")
                }
                Text(refreshingMixes ? "Собираю…" : "Обновить")
            }
            .font(.footnote.weight(.semibold))
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(Theme.surfaceHigh, in: Capsule())
            .overlay(Capsule().stroke(Color.white.opacity(0.08)))
            .tapTarget()
        }
        .buttonStyle(.plain)
        .disabled(refreshingMixes)
        .accessibilityLabel("Обновить миксы")
    }

    @ViewBuilder
    private var favoriteShelves: some View {
        let favTracks = (favorites.tracks ?? []).map(\.asTrack)
        if !favTracks.isEmpty {
            Shelf(title: "Любимые песни") {
                ForEach(favTracks) { t in
                    TrackCard(track: t) { player.playMix("favorites", startTrackId: t.id) }
                        .contextMenu { TrackMenu(track: t, sharing: $sharing) }
                }
            }
        }
        if let favArtists = favorites.artists, !favArtists.isEmpty {
            Shelf(title: "Любимые артисты") { ForEach(favArtists) { ArtistCard(artist: $0) } }
        }
        if let favAlbums = favorites.albums, !favAlbums.isEmpty {
            Shelf(title: "Любимые альбомы") { ForEach(favAlbums) { AlbumCard(album: $0) } }
        }
    }

    @ViewBuilder
    private var discoveryShelves: some View {
        if let recTracks = recs.tracks, !recTracks.isEmpty {
            Shelf(title: "Похожее на любимое", subtitle: recs.explanation ?? "по звучанию и лайкам") {
                ForEach(recTracks) { t in
                    TrackCard(track: t) {
                        player.play(["track_ids": recTracks.map(\.id), "start_track_id": t.id,
                                     "name": "Похожее на любимое"])
                    }
                    .contextMenu { TrackMenu(track: t, sharing: $sharing) }
                }
            }
        } else if loaded, let hint = recs.hint {
            EmptyHint(text: hint)
        }

        if !newTips.isEmpty {
            Shelf(title: "Открытия", subtitle: "новое в библиотеке") {
                ForEach(newTips) { TipCard(tip: $0) }
            }
        }
        if !oldTips.isEmpty {
            Shelf(title: "Давно не звучало") {
                ForEach(oldTips) { TipCard(tip: $0) }
            }
        }
    }

    @ViewBuilder
    private var catalogShelves: some View {
        if !artists.isEmpty {
            Shelf(title: "Артисты") { ForEach(artists) { ArtistCard(artist: $0) } }
        }
        if !albums.isEmpty {
            Shelf(title: "Альбомы") { ForEach(albums) { AlbumCard(album: $0) } }
        }
        if !tracks.isEmpty {
            Shelf(title: "Треки") {
                ForEach(tracks) { t in
                    TrackCard(track: t) { player.play(["track_id": t.id, "name": t.displayTitle]) }
                        .contextMenu { TrackMenu(track: t, sharing: $sharing) }
                }
            }
        }
        if loaded && mixes.isEmpty && tracks.isEmpty {
            if loadIssue == nil { EmptyHint(text: "Библиотека пуста или сервер ещё индексирует треки.") }
        }
    }

    private func playMix(_ mix: Mix) {
        guard mix.ready != false else {
            app.show(mix.kind == "later" || mix.kind == "favorites" ? mix.metaLabel : "Микс не собран — нажми «Обновить» у миксов")
            return
        }
        player.playMix(mix.kind)
    }

    // MARK: Data

    private func load() async {
        guard !loadingHome else { return }
        loadingHome = true
        defer { loadingHome = false }
        let api = app.api
        async let m = loadResult({ try await api.mixes() })
        async let r = loadResult({ try await api.recommendFavorites() })
        async let n = loadResult({ try await api.discover(resurfaced: false) })
        async let o = loadResult({ try await api.discover(resurfaced: true) })
        async let ar = loadResult({ try await api.artists(limit: 28) })
        async let al = loadResult({ try await api.albums(limit: 28) })
        async let tr = loadResult({ try await api.library(limit: 36) })
        async let p = loadResult({ try await api.profile() })
        async let f = loadResult({ try await api.favorites() })
        let (mix, rec, fresh, resurfaced, art, alb, catalog, profile, fav) = await (m, r, n, o, ar, al, tr, p, f)
        guard !Task.isCancelled else { return }
        if let value = try? mix.get() { mixes = value }
        if let value = try? rec.get() { recs = value }
        if let value = try? fresh.get() { newTips = value }
        if let value = try? resurfaced.get() { oldTips = value }
        if let value = try? art.get() { artists = value }
        if let value = try? alb.get() { albums = value }
        if let value = try? catalog.get() { tracks = value }
        if let value = try? profile.get() { maturity = value.maturity }
        if let value = try? fav.get() { applyFavorites(value) }
        loadIssue = [mix.loadIssue, rec.loadIssue, fresh.loadIssue, resurfaced.loadIssue, art.loadIssue,
                     alb.loadIssue, catalog.loadIssue, profile.loadIssue, fav.loadIssue].compactMap { $0 }.first
        loaded = true
    }

    private func loadFavorites() async {
        let api = app.api
        async let f = loadResult({ try await api.favorites() })
        async let m = loadResult({ try await api.mixes() })
        async let r = loadResult({ try await api.recommendFavorites() })
        let (fav, mix, recommendations) = await (f, m, r)
        guard !Task.isCancelled else { return }
        if let value = try? fav.get() { applyFavorites(value) }
        if let value = try? mix.get() { mixes = value }
        if let value = try? recommendations.get() { recs = value }
        if let issue = [fav.loadIssue, mix.loadIssue, recommendations.loadIssue].compactMap({ $0 }).first {
            loadIssue = issue
        }
    }

    private func applyFavorites(_ fav: FavoritesResponse) {
        favorites = fav
        app.favoriteTracks = Set((fav.tracks ?? []).map(\.trackId))
        app.favoriteArtists = Set((fav.artists ?? []).map(\.artist))
        app.favoriteAlbums = Set((fav.albums ?? []).map(\.id))
    }

    private func reloadMixes() async {
        do {
            let value = try await app.api.mixes()
            try Task.checkCancellation()
            mixes = value
        } catch {
            if let issue = LoadIssue.from(error) { app.show(issue.message) }
        }
    }

    private func refreshMixes() async {
        guard !refreshingMixes else { return }
        refreshingMixes = true
        defer { refreshingMixes = false }
        do {
            guard let id = try await app.api.enqueueJob("mix_pack") else {
                app.show("Сервер не вернул номер задания. Проверяю текущие миксы")
                await reloadMixes()
                return
            }
            app.show("Собираю миксы…")
            for _ in 0..<300 {
                try await Task.sleep(nanoseconds: 2_000_000_000)
                let job = try await app.api.job(id)
                switch job.status {
                case "done":
                    await reloadMixes()
                    return
                case "failed", "error", "cancelled":
                    app.show(job.error.nonEmpty ?? "Не удалось обновить миксы")
                    return
                default:
                    continue
                }
            }
            app.show("Миксы ещё собираются. Обнови экран позже")
        } catch {
            if let issue = LoadIssue.from(error) { app.show(issue.message) }
        }
    }
}

struct TipCard: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @EnvironmentObject var player: PlayerController
    let tip: DiscoverTip

    var body: some View {
        Button {
            if let ids = tip.trackIds, !ids.isEmpty {
                player.play(["track_ids": ids, "name": tip.album ?? tip.artist ?? "Открытие"])
            } else {
                player.playCatalog(artist: tip.artist, album: tip.album)
            }
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                ArtworkView(trackId: tip.coverTrackId, size: 256, fallback: tip.album ?? "♪", cornerRadius: 12)
                    .frame(width: 160, height: 160)
                Text(tip.album ?? "—").font(.subheadline.weight(.semibold)).lineLimit(typeSize.isAccessibilitySize ? nil : 1)
                Text(tip.artist ?? "").font(.caption).foregroundStyle(Theme.muted).lineLimit(typeSize.isAccessibilitySize ? nil : 1)
                if let why = tip.explanation.nonEmpty {
                    Text(why).font(.caption2).foregroundStyle(Theme.muted).lineLimit(typeSize.isAccessibilitySize ? nil : 2)
                }
            }
            .frame(width: 160, alignment: .leading)
        }
        .buttonStyle(.plain)
    }
}


/// The home radio hero. Artist photos are validated before this view receives
/// them; unsuitable artwork automatically becomes a soft cover-derived scene.
private struct RadioCard: View {
    @ScaledMetric(relativeTo: .body) private var scaledHeight: CGFloat = 390
    @Environment(\.dynamicTypeSize) private var textSize
    @State private var showDots = true
    private var minimumCardHeight: CGFloat {
        HomeLayout.heroHeight(scaledHeight, banner: recapYear != nil, mini: player.current != nil, size: textSize)
    }
    @State private var contentHeight: CGFloat = 0
    private var cardHeight: CGFloat { max(minimumCardHeight, contentHeight) }
    @ScaledMetric(relativeTo: .body) private var headlineWidth: CGFloat = 180
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @EnvironmentObject var player: PlayerController
    @ObservedObject var morning: MorningStore
    @State private var page: Int? = 1
    @StateObject private var mistInput = HomeMistInput()
    @State private var mistVisible = true
    @AppStorage("morning.seen") private var seen = ""

    let heroArtist: String?
    let fallbackTrackId: Int?
    let animate: Bool
    let loaded: Bool
    @ObservedObject var backdrop: RadioBackdropPresentation
    let recapYear: Int?
    let openRecap: () -> Void

    private var paletteTrack: Int? {
        if page == 0, let id = morning.today?.tracks.first(where: { $0.artwork != nil })?.id {
            return id
        }
        return fallbackTrackId
    }

    private let moods = [
        MoodPreset(name: "Бодрое", icon: "bolt.fill", color: .energy),
        MoodPreset(name: "Спокойное", icon: "leaf.fill", color: .calm),
        MoodPreset(name: "Весёлое", icon: "face.smiling", color: .happy),
        MoodPreset(name: "Грустное", icon: "cloud.rain.fill", color: .sad),
    ]

    private var radioOn: Bool { player.current != nil && !player.fixed && !player.offlineMode }
    private var radioPlaying: Bool { radioOn && player.isPlaying }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(spacing: 0) {
                if let recapYear {
                    YearRecapBanner(year: recapYear, open: openRecap)
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    RadioPagesLayout(minimumHeight: minimumCardHeight) {
                        MorningCard(store: morning, fallbackArtist: heroArtist, motion: mistInput.portrait)
                            .radioPageTransition(reduceMotion: reduceMotion)
                            .id(0)
                        radio
                            .radioPageTransition(reduceMotion: reduceMotion)
                            .id(1)
                    }
                    .scrollTargetLayout()
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
                    .onGeometryChange(for: CGFloat.self) { proxy in
                        let x = proxy.frame(in: .scrollView(axis: .horizontal)).minX
                        return HomeMistInput.Frame.progress(offset: -x, pageWidth: proxy.size.width / 2)
                    } action: { progress in
                        mistInput.pageProgress = progress
                    }
                }
                .scrollTargetBehavior(.paging)
                .defaultScrollAnchor(.trailing)
                .scrollPosition(id: $page, anchor: .center)
                .frame(height: cardHeight)
                .clipped()
                .onChange(of: page) { previous, current in
                    guard let current else { return }
                    if current == 0 { seen = morning.signature }
                    if previous != nil && mistVisible { Haptics.tap() }
                }
                .onChange(of: morning.signature) { if page == 0 { seen = $0 } }
            }
            .background {
                MusicMist(colors: backdrop.colors, animate: animate && mistVisible, style: .home(cardHeight),
                          isPlaying: player.isPlaying, meter: player.audioMeter, input: mistInput)
                    .mask {
                        LinearGradient(stops: [
                            .init(color: .clear, location: 0),
                            .init(color: .white.opacity(0.16), location: 0.05),
                            .init(color: .white, location: 0.22),
                            .init(color: .white, location: 0.76),
                            .init(color: .white.opacity(0.16), location: 0.95),
                            .init(color: .clear, location: 1)
                        ], startPoint: .top, endPoint: .bottom)
                    }
                    .padding(.vertical, -HomeMistInput.bleed)
            }
            .contentShape(Rectangle())
            .simultaneousGesture(SpatialTapGesture().onEnded { tap in
                mistInput.respond(at: tap.location)
            })
            .simultaneousGesture(DragGesture(minimumDistance: 16).onChanged { drag in
                mistInput.respond(at: drag.location)
            })
            .onGeometryChange(for: Bool.self) { proxy in
                proxy.frame(in: .scrollView(axis: .vertical)).maxY > 0
            } action: { visible in
                mistVisible = visible
            }
            .padding(.horizontal, -16)
            .task(id: paletteTrack) {
                if let paletteTrack { await backdrop.loadPalette(for: paletteTrack) }
            }
            HStack(spacing: 0) {
                ForEach(0..<2) { i in
                    let fresh = i == 0 && !morning.signature.isEmpty && seen != morning.signature
                    Button { withAnimation(reduceMotion ? nil : .spring(duration: 0.36, bounce: 0.08)) { page = i } } label: {
                        Capsule().fill(fresh ? Theme.accent : Theme.cream.opacity(i == page ? 1 : 0.3))
                            .frame(width: i == page ? 19 : 7, height: 7)
                            .animation(reduceMotion ? nil : .spring(duration: 0.35, bounce: 0.12), value: page)
                            .shadow(color: fresh ? Theme.accent : .clear, radius: 5)
                            .tapTarget()
                    }
                    .accessibilityLabel(i == 0 ? "Утренний выпуск" : "Радио")
                    .accessibilityAddTraits(i == page ? .isSelected : [])
                }
            }
            .frame(maxWidth: .infinity)
            .onGeometryChange(for: Bool.self) { proxy in
                proxy.frame(in: .scrollView(axis: .vertical)).minY >= 0
            } action: { showDots = $0 }
            .opacity(showDots ? 1 : 0)
            .allowsHitTesting(showDots)
            .accessibilityHidden(!showDots)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: showDots)
            moodButtons
        }
    }

    private var radio: some View {
            ZStack(alignment: .leading) {
                RadioArtistBackdrop(presentation: backdrop, artist: heroArtist, loaded: loaded,
                                    motion: mistInput.portrait)
                    .allowsHitTesting(false)

                VStack(alignment: .leading, spacing: 12) {
                    Text("НАСТРОЙСЯ НА СВОЁ")
                        .font(.caption.weight(.bold))
                        .tracking(2)
                        .foregroundStyle(Theme.accentBright)

                    Text("Твой день.\nТвоя музыка.")
                        .musikDisplay(24)
                        .frame(maxWidth: headlineWidth, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)

                    Spacer(minLength: 4)

                    VStack(alignment: .leading, spacing: 10) {
                        Button {
                            Haptics.press()
                            if radioOn { player.togglePlay() } else { player.startRadio() }
                        } label: {
                            Label(radioPlaying ? "Пауза радио" : "Включить радио",
                                  systemImage: radioPlaying ? "pause.fill" : "play.fill")
                                .font(.subheadline.weight(.semibold))
                                .frame(minWidth: 146, minHeight: 20)
                        }
                        .buttonStyle(PrimaryButtonStyle())

                        Button { player.playMix("favorites") } label: {
                            Label("Вспомнить любимое", systemImage: "heart")
                                .font(.footnote.weight(.semibold))
                                .padding(.horizontal, 12)
                                .frame(minWidth: 170, minHeight: 40)
                                .background(Theme.glass.opacity(0.36), in: Capsule())
                                .overlay(Capsule().stroke(Theme.playerLabel.opacity(0.3)))
                                .tapTarget()
                        }
                        .buttonStyle(.plain)
                    }
                    .disabled(player.busy)

                    if radioOn, let track = player.current {
                        MarqueeText(text: "\(track.displayArtist) · \(track.displayTitle)", font: .caption,
                                    active: animate && mistVisible && page == 1)
                            .foregroundStyle(Theme.playerLabel.opacity(0.86))
                            .shadow(color: Theme.glass.opacity(0.85), radius: 3)
                    }
                }
                .padding(.horizontal, 22)
                .padding(.vertical, 16)
                .foregroundStyle(Theme.playerLabel)
            }
            .frame(maxHeight: .infinity)
    }

    private var moodButtons: some View {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(moods) { mood in
                        Button { player.startRadio(mood: mood.name) } label: {
                            Label(mood.name, systemImage: mood.icon)
                        }
                        .buttonStyle(MoodHeroButtonStyle(color: mood.color))
                        .disabled(player.busy)
                        .accessibilityLabel("Включить радио: \(mood.name)")
                    }
                }
            }
    }

    private struct MoodPreset: Identifiable {
        let name: String
        let icon: String
        let color: MoodSwatch
        var id: String { name }
    }
}

// Measure both pages at the scroll viewport's width without imposing its previous height.
// The taller page sets the shared height, even when it is offscreen.
struct RadioPagesLayout: Layout {
    let minimumHeight: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        var size = CGSize(width: 0, height: minimumHeight)
        for page in subviews {
            let ideal = page.sizeThatFits(.unspecified)
            size.width += ideal.width
            size.height = max(size.height, ceil(ideal.height))
        }
        return size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard !subviews.isEmpty else { return }
        let width = bounds.width / CGFloat(subviews.count)
        for (index, page) in subviews.enumerated() {
            page.place(at: CGPoint(x: bounds.minX + CGFloat(index) * width, y: bounds.minY),
                       anchor: .topLeading, proposal: ProposedViewSize(width: width, height: bounds.height))
        }
    }
}

private extension View {
    func radioPageTransition(reduceMotion: Bool) -> some View {
        frame(maxWidth: .infinity, maxHeight: .infinity)
            .containerRelativeFrame(.horizontal)
            .scrollTransition(.interactive, axis: .horizontal) { content, phase in
                let progress = reduceMotion ? 0 : abs(Double(phase.value))
                return content
                    .scaleEffect(1 - 0.04 * CGFloat(progress), anchor: .bottom)
                    .opacity(1 - 0.35 * progress)
            }
    }
}

enum HomeLayout {
    static func heroHeight(_ scaled: CGFloat, banner: Bool, mini: Bool, size: DynamicTypeSize) -> CGFloat {
        banner && mini && size <= .large ? max(320, scaled - 40) : scaled
    }
}

// Opaque endpoints keep the label contrast independent of the moving mist.
enum MoodSwatch: CaseIterable {
    case energy, calm, happy, sad

    func colors(dark: Bool) -> (start: UInt32, end: UInt32, ink: UInt32) {
        switch (self, dark) {
        case (.energy, true): return (0xFF9850, 0xED762D, 0x201007)
        case (.happy, true): return (0xFFB672, 0xF99250, 0x201007)
        case (.calm, true): return (0x97BEA0, 0x79A48A, 0x102016)
        case (.calm, false): return (0x436B51, 0x355842, 0xFFFFFF)
        case (.energy, false): return (0xA4420A, 0x853306, 0xFFFFFF)
        case (.happy, false): return (0x974616, 0x79320C, 0xFFFFFF)
        case (.sad, _): return (0x755B51, 0x5D473F, 0xFFFFFF)
        }
    }
}

private struct MoodHeroButtonStyle: ButtonStyle {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let color: MoodSwatch

    func makeBody(configuration: Configuration) -> some View {
        let fill = color.colors(dark: scheme == .dark)
        configuration.label
            .font(.footnote.weight(.semibold))
            .padding(.horizontal, 15)
            .padding(.vertical, 12)
            .background {
                Capsule()
                    .fill(LinearGradient(colors: [Color(hex: fill.start), Color(hex: fill.end)],
                                         startPoint: .topLeading, endPoint: .bottomTrailing))
                    .overlay(alignment: .topLeading) {
                        HStack(spacing: 5) {
                            ForEach(0..<8, id: \.self) { _ in
                                Capsule().fill(Color.white.opacity(0.07)).frame(width: 2, height: 34)
                            }
                        }
                        .rotationEffect(.degrees(28))
                        .offset(x: 8, y: -8)
                        .clipShape(Capsule())
                    }
            }
            .overlay(Capsule().stroke(Color.white.opacity(0.12)))
            .foregroundStyle(Color(hex: fill.ink))
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.96 : 1)
    }
}

/// Small wrapping rows for mood buttons and artist chips (iOS 16).
struct MoodLayout: Layout {
    var spacing: CGFloat = 8
    var centered = false

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(subviews, width: proposal.width ?? 320).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let result = arrange(subviews, width: bounds.width)
        for (index, point) in result.points.enumerated() {
            subviews[index].place(at: CGPoint(x: bounds.minX + point.x, y: bounds.minY + point.y),
                                  anchor: .topLeading,
                                  proposal: ProposedViewSize(width: bounds.width, height: nil))
        }
    }

    private func arrange(_ subviews: Subviews, width: CGFloat) -> (size: CGSize, points: [CGPoint]) {
        var points: [CGPoint] = []
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(ProposedViewSize(width: width, height: nil))
            if x > 0 && x + size.width > width {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            points.append(CGPoint(x: x, y: y))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
        if centered {
            var start = 0
            while start < points.count {
                var end = start + 1
                while end < points.count && points[end].y == points[start].y { end += 1 }
                let last = end - 1
                let right = points[last].x + subviews[last].sizeThatFits(ProposedViewSize(width: width, height: nil)).width
                for index in start..<end { points[index].x += max(0, (width - right) / 2) }
                start = end
            }
        }
        return (CGSize(width: width, height: y + rowHeight), points)
    }
}

/// Three bars bouncing while the radio plays.
private struct SoundBars: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var up = false

    var body: some View {
        HStack(alignment: .bottom, spacing: 4) {
            ForEach(0..<3, id: \.self) { i in
                Capsule()
                    .frame(width: 5, height: up ? [22, 14, 26][i] : [10, 24, 12][i])
                    .animation(reduceMotion ? nil : .easeInOut(duration: [0.45, 0.35, 0.5][i]).repeatForever(autoreverses: true), value: up)
            }
        }
        .frame(height: 28)
        .onAppear { up = !reduceMotion }
        .onChange(of: reduceMotion) { up = !$0 }
    }
}

private struct PressScaleStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
    }
}
