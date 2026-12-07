import SwiftUI

struct NowPlayingView: View {
    enum Pane: String, CaseIterable, Identifiable {
        case queue = "Дальше"
        case lyrics = "Текст"
        var id: String { rawValue }
    }

    @EnvironmentObject var app: AppState
    @EnvironmentObject var player: PlayerController
    @EnvironmentObject var offline: OfflineStore
    @Environment(\.dismiss) private var dismiss

    @State private var pane: Pane = .queue
    @State private var showEqualizer = false
    @GestureState private var draggingLyrics = false
    @State private var resumeLyricsAt: TimeInterval = 0
    @State private var followedLine: LyricsLineID?

    var body: some View {
        ZStack {
            CoverBackdrop(trackId: player.current?.id)
            if let track = player.current {
                GeometryReader { geo in
                ScrollViewReader { scroller in
                ScrollView {
                    LazyVStack(spacing: 20) {
                        PlayerScreenLayout(viewportHeight: geo.size.height) {
                            topBar(track) {
                                pane = .lyrics
                                followedLine = nil
                                withAnimation(.easeInOut(duration: 0.35)) {
                                    scroller.scrollTo("pane", anchor: .top)
                                }
                            } onQueue: {
                                pane = .queue
                                withAnimation(.easeInOut(duration: 0.35)) {
                                    scroller.scrollTo("pane", anchor: .top)
                                }
                            }
                            ArtworkView(trackId: track.id, size: 640, fallback: track.displayTitle, cornerRadius: 28)
                                .overlay(RoundedRectangle(cornerRadius: 28).stroke(Color.white.opacity(0.12)))
                                .shadow(color: .black.opacity(0.5), radius: 32, y: 18)
                                // shrinks only while the listener has paused; the short pause
                                // between tracks (waiting for the server) must not make it breathe
                                .scaleEffect(coverActive ? 1 : 0.94)
                                .animation(.spring(response: 0.4, dampingFraction: 0.8), value: coverActive)
                                .modifier(PlayerSwipe(onDismiss: { dismiss() }))
                            titleBlock(track)
                            SeekBar()
                            transport
                            actions(track)
                            similarButton(track)
                        }
                        VStack(spacing: 14) {
                            switch pane {
                            case .queue: upNext
                            case .lyrics: LyricsView(trackId: track.id).id(track.id)
                            }
                        }
                        .id("pane")
                    }
                    .frame(width: geo.size.width)
                    .padding(.bottom, 32)
                }
                .frame(width: geo.size.width)
                .clipped()
                .coordinateSpace(name: "playerScroll")
                .simultaneousGesture(
                    DragGesture(minimumDistance: 12)
                        .updating($draggingLyrics) { _, dragging, _ in dragging = true },
                    including: pane == .lyrics ? .all : .subviews
                )
                .onChange(of: draggingLyrics) { dragging in
                    if !dragging { resumeLyricsAt = ProcessInfo.processInfo.systemUptime + 3 }
                }
                .onPreferenceChange(ActiveLyricsLine.self) { line in
                    guard let line, pane == .lyrics, line.id.trackId == track.id,
                          line.id != followedLine else { return }
                    followedLine = line.id
                    guard !draggingLyrics, ProcessInfo.processInfo.systemUptime >= resumeLyricsAt,
                          line.frame.maxY >= geo.size.height * 0.8 || line.frame.minY < 12
                    else { return }
                    withAnimation(.easeInOut(duration: 0.35)) {
                        scroller.scrollTo(line.id, anchor: .center)
                    }
                }
                }
                }
            } else {
                VStack(spacing: 12) {
                    Text("Ничего не играет").font(.title3.weight(.semibold))
                    Button("Включить радио") {
                        Haptics.press()
                        player.startRadio()
                    }
                        .buttonStyle(PrimaryButtonStyle())
                }
            }
        }
        .tint(.white)
        .overlay(alignment: .top) { ToastView().padding(.top, 62) }
        .sheet(isPresented: $showEqualizer) { EqualizerView() }
    }

    /// Full size while playing, loading or waiting for the next track; smaller only when paused.
    private var coverActive: Bool { player.isPlaying || player.isBuffering || player.busy }

    // MARK: Parts

    private func topBar(_ track: Track, onLyrics: @escaping () -> Void, onQueue: @escaping () -> Void) -> some View {
        HStack {
            Button { dismiss() } label: {
                Image(systemName: "chevron.down").font(.title3.weight(.semibold))
                    .frame(width: 44, height: 44)
            }
            .accessibilityLabel("Свернуть плеер")
            CensoredTrackButton(trackId: track.id)
                .id(track.id)
            Spacer()
            if let track = player.current {
                if let url = app.shareURL(track: track) {
                    SwiftUI.ShareLink(item: url) {
                        Image(systemName: "square.and.arrow.up").font(.title3)
                            .frame(width: 44, height: 44)
                    }
                    .accessibilityLabel("Поделиться")
                }
                Menu {
                    Button { player.startRadio(seed: track.id) } label: {
                        Label("Радио от трека", systemImage: "dot.radiowaves.left.and.right")
                    }
                    .disabled(player.busy || !player.networkUp)
                    Button(action: onLyrics) {
                        Label("Текст", systemImage: "text.alignleft")
                    }
                    Button(action: onQueue) {
                        Label("Дальше", systemImage: "list.bullet")
                    }
                    if let url = app.shareURL(track: track) {
                        SwiftUI.ShareLink(item: url) {
                            Label("Поделиться", systemImage: "square.and.arrow.up")
                        }
                    }
                    Button { showEqualizer = true } label: {
                        Label("Эквалайзер", systemImage: "slider.horizontal.3")
                    }
                    Button(role: .destructive) { player.hide(.track) } label: {
                        Label("Скрыть этот трек", systemImage: "eye.slash")
                    }
                    if let artist = track.artist.nonEmpty {
                        Button(role: .destructive) { player.hide(.artist) } label: {
                            Label("Скрыть артиста «\(artist)»", systemImage: "person.crop.circle.badge.xmark")
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis.circle").font(.title3)
                        .frame(width: 44, height: 44)
                }
                .accessibilityLabel("Меню трека")
            } else {
                Color.clear.frame(width: 24, height: 24)
            }
        }
        .padding(.horizontal, 12)
        // the title sits in the middle of the screen whatever the buttons on the sides are
        .overlay(alignment: .center) {
            VStack(spacing: 2) {
                Text((player.listName ?? (player.fixed ? "Плейлист" : "Моё радио")).uppercased())
                    .font(.caption.weight(.bold))
                    .tracking(4)
                    .lineLimit(1)
                if player.offlineMode {
                    Label("офлайн · с телефона", systemImage: "wifi.slash")
                        .font(.caption2)
                        .foregroundStyle(Color.white)
                } else {
                    Text(Labels.maturity(player.maturity))
                        .font(.caption2)
                        .foregroundStyle(Color.white.opacity(0.8))
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 110)
            .allowsHitTesting(false)
        }
    }

    private func titleBlock(_ track: Track) -> some View {
        VStack(spacing: 6) {
            HStack(spacing: 12) {
                Group {
                    if let artist = track.artist.nonEmpty {
                        Button { app.pendingRoute = .artist(artist) } label: {
                            artistAvatar(track)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Открыть карточку артиста «\(artist)»")
                    } else {
                        artistAvatar(track).accessibilityHidden(true)
                    }
                }
                .task { await ArtistPhotos.shared.refresh(app.api) }
                VStack(alignment: .leading, spacing: 3) {
                    MarqueeText(text: track.displayTitle, font: .display(20))
                    HStack(spacing: 5) {
                        if let artist = track.artist.nonEmpty {
                            Button { app.pendingRoute = .artist(artist) } label: {
                                Text(artist)
                            }
                        }
                        if track.artist.nonEmpty != nil, track.album.nonEmpty != nil {
                            Text("·")
                        }
                        if let album = track.album.nonEmpty {
                            Button { app.pendingRoute = .album(artist: track.artist, album: album) } label: {
                                Text(album)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                    .font(.subheadline)
                    .foregroundStyle(Color.white.opacity(0.72))
                    .lineLimit(1)
                }
            }
            .frame(minHeight: 52)
            TrackInfoLine(trackId: track.id)
                .frame(maxWidth: .infinity, alignment: .center)
        }
        .padding(.horizontal, 24)
    }

    private func artistAvatar(_ track: Track) -> some View {
        ArtistAvatar(artist: track.displayArtist, coverTrackId: nil, size: 96, cornerRadius: 24)
            .frame(width: 48, height: 48)
            .contentShape(Rectangle())
    }

    private var transport: some View {
        HStack(spacing: 0) {
            Group {
            Button {
                Haptics.tap()
                if player.disliked { player.undislike() } else { player.dislikeAndSkip() }
            } label: {
                Image(systemName: player.disliked ? "hand.thumbsdown.fill" : "hand.thumbsdown")
                    .foregroundStyle(player.disliked ? Theme.accentBright : .white)
                    .frame(minHeight: 44)
            }
            .disabled(player.busy)
            .accessibilityLabel(player.disliked ? "Снять дизлайк" : "Дизлайк и пропустить")
            Button {
                Haptics.tap()
                player.back()
            } label: {
                Image(systemName: "backward.end.fill").font(.title2)
                    .frame(width: 44, height: 44)
            }
            .accessibilityLabel("Предыдущий трек")
            Button {
                Haptics.press()
                player.togglePlay()
            } label: {
                ZStack {
                    Circle()
                        .fill(Theme.accent)
                        .frame(width: 60, height: 60)
                        .shadow(color: Theme.accent.opacity(0.32), radius: 18, y: 8)
                    if player.isBuffering || player.busy {
                        ProgressView().tint(.white)
                    } else {
                        Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 24, weight: .bold))
                            .foregroundStyle(.white)
                    }
                }
            }
            .accessibilityLabel(player.isPlaying ? "Пауза" : "Воспроизвести")
            Button {
                Haptics.tap()
                player.skip()
            } label: {
                Image(systemName: "forward.end.fill").font(.title2)
                    .frame(width: 44, height: 44)
            }
            .disabled(player.busy)
            .accessibilityLabel("Следующий трек")
            LikeChip()
                .font(.title2)
            }
            .frame(maxWidth: .infinity)
        }
        .padding(.horizontal, 10)
        .font(.title3)
        .buttonStyle(.plain)
        .foregroundStyle(.white)
    }

    /// Secondary controls sit below the five transport buttons, as in the reference.
    private func actions(_ track: Track) -> some View {
        HStack {
            Button {
                Haptics.tap()
                player.toggleRepeat()
            } label: {
                Image(systemName: player.repeatTrack ? "repeat.1" : "repeat")
                    .font(.title3)
                    .foregroundStyle(player.repeatTrack ? Theme.accentBright : .white)
            }
            .accessibilityLabel("Повтор трека")
            .accessibilityValue(player.repeatTrack ? "Включён" : "Выключен")
            Spacer(minLength: 12)
            Button {
                Haptics.tap()
                if player.fixed || player.offlineMode {
                    if player.offlineMode {
                        player.playOffline(player.playlist, shuffle: true)
                    } else {
                        player.play(["track_ids": player.playlist.shuffled().map(\.id),
                                     "name": player.listName ?? "Плейлист"])
                    }
                } else {
                    player.startRadio()
                }
            } label: {
                Image(systemName: player.fixed || player.offlineMode ? "shuffle" : "arrow.clockwise").font(.title3)
            }
            .disabled(player.busy)
            .accessibilityLabel(player.fixed || player.offlineMode ? "Перемешать" : "Обновить радио")
            Spacer(minLength: 12)
            Button {
                Haptics.tap()
                offline.save(track)
            } label: {
                Group {
                    if offline.downloading.contains(track.id) {
                        ProgressView().tint(.white)
                    } else {
                        Image(systemName: offline.isSaved(track.id) ? "checkmark" : "arrow.down.to.line")
                    }
                }
            }
            .disabled(offline.downloading.contains(track.id) || offline.isSaved(track.id))
            .accessibilityLabel(offline.isSaved(track.id) ? "Сохранено на телефон" : "Скачать трек")
        }
        .buttonStyle(PlayerUtilityStyle())
        .font(.title3)
        .padding(.horizontal, 24)
    }

    private func similarButton(_ track: Track) -> some View {
        Button {
            Haptics.press()
            player.playSimilarNow()
        } label: {
            VStack(spacing: 3) {
                Text("Похожее на трек")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Theme.accentBright)
                HStack(spacing: 6) {
                    Image(systemName: "play.fill").font(.footnote)
                    Text(track.displayTitle)
                        .font(.headline)
                        .lineLimit(1)
                }
                .foregroundStyle(.white)
            }
            .frame(maxWidth: .infinity)
            .frame(minHeight: 56)
            .background {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(Color.black.opacity(0.24))
                    .overlay {
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .fill(LinearGradient(colors: [Theme.accent.opacity(0.24), .clear,
                                                         Theme.accentBright.opacity(0.12)],
                                                 startPoint: .topLeading, endPoint: .bottomTrailing))
                    }
            }
            .overlay(RoundedRectangle(cornerRadius: 18).stroke(Color.white.opacity(0.12)))
            .contentShape(RoundedRectangle(cornerRadius: 18))
        }
        .buttonStyle(.plain)
        .disabled(player.busy || !player.networkUp)
        .padding(.horizontal, 24)
    }

    @ViewBuilder
    private var upNext: some View {
        LazyVStack(alignment: .leading, spacing: 14) {
            if player.fixed {
                let playlist = player.playlist
                Text("В этом списке · \(playlist.count)")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Color.white.opacity(0.7))
                ForEach(playlist.indices, id: \.self) { i in
                    let t = playlist[i]
                    TrackRow(track: t, index: i) {
                        player.jump(trackId: t.id, index: player.offlineMode ? i : (t.position ?? i))
                    }
                }
            } else {
                let queue = player.queue
                Text("Дальше в радио")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Color.white.opacity(0.7))
                ForEach(queue.indices, id: \.self) { i in
                    let item = queue[i]
                    QueueRow(item: item) {
                        player.jump(trackId: item.trackId, index: i)
                    }
                }
                if queue.isEmpty {
                    EmptyHint(text: "Очередь пополнится после следующего трека")
                }
            }
        }
        .padding(.horizontal, 20)
    }
}

private struct CensoredTrackButton: View {
    @EnvironmentObject var app: AppState
    @EnvironmentObject var player: PlayerController
    let trackId: Int

    @State private var submitting = false

    var body: some View {
        Button {
            submitting = true
            Haptics.tap()
            Task {
                defer { submitting = false }
                do {
                    try await app.api.addCensoredTrack(trackId: trackId)
                    app.show("Трек добавлен в список /censored")
                } catch {
                    app.show(error)
                }
            }
        } label: {
            Image(systemName: "exclamationmark.bubble")
                .font(.title3)
                .frame(width: 44, height: 44)
        }
        .disabled(submitting || !player.networkUp || app.offlineLaunch)
        .accessibilityLabel("Трек с цензурой")
    }
}

private struct QueueRow: View {
    let item: QueueItem
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                ArtworkView(trackId: item.trackId, size: 96, fallback: item.title ?? "♪", cornerRadius: 6)
                    .frame(width: 44, height: 44)
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.title.nonEmpty ?? "#\(item.trackId)").lineLimit(1)
                    HStack(spacing: 6) {
                        Text(item.artist ?? "").lineLimit(1)
                        if let why = Labels.why(item) {
                            Text(why).italic().foregroundStyle(Color.white.opacity(0.8)).lineLimit(1)
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(Color.white.opacity(0.7))
                }
                Spacer(minLength: 8)
                Text(formatTime(item.duration))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(Color.white.opacity(0.7))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// The seek bar: redraws with the clock without touching the rest of the screen.
/// A tap anywhere on the line jumps there; dragging scrubs, the seek happens on release.
private struct SeekBar: View {
    @EnvironmentObject var player: PlayerController
    @EnvironmentObject var clock: PlaybackClock
    @State private var scrubbing = false
    @State private var scrub: Double = 0

    var body: some View {
        let total = max(clock.duration, 1)
        let value = scrubbing ? scrub : min(clock.position, total)
        VStack(spacing: 4) {
            GeometryReader { geo in
                let width = max(geo.size.width, 1)
                let x = CGFloat(value / total) * width
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.25)).frame(height: scrubbing ? 8 : 5)
                    Capsule().fill(Theme.accentBright).frame(width: max(x, 0), height: scrubbing ? 8 : 5)
                    Circle()
                        .fill(Color(hex: 0xFFF4EC))
                        .frame(width: scrubbing ? 22 : 14, height: scrubbing ? 22 : 14)
                        .shadow(color: .black.opacity(0.3), radius: 3)
                        .offset(x: min(max(x - (scrubbing ? 11 : 7), -4), width - 10))
                }
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { g in
                            scrub = Double(min(max(g.location.x / width, 0), 1)) * total
                            if !scrubbing { withAnimation(.easeOut(duration: 0.15)) { scrubbing = true } }
                        }
                        .onEnded { g in
                            let target = Double(min(max(g.location.x / width, 0), 1)) * total
                            scrub = target
                            player.seek(to: target)
                            withAnimation(.easeOut(duration: 0.2)) { scrubbing = false }
                        }
                )
            }
            .frame(height: 28)
            .animation(.easeOut(duration: 0.15), value: scrubbing)
            HStack {
                Text(formatTime(scrubbing ? scrub : clock.position))
                Spacer()
                Text(formatTime(clock.duration))
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(Color.white.opacity(0.7))
        }
        .padding(.horizontal, 24)
    }
}

private struct LyricsLineID: Hashable {
    let trackId: Int
    let index: Int
}

private struct ActiveLyricsLine: PreferenceKey {
    struct Measurement: Equatable {
        let id: LyricsLineID
        let frame: CGRect
    }

    typealias Value = Measurement?

    static var defaultValue: Value { nil }

    static func reduce(value: inout Value, nextValue: () -> Value) {
        value = nextValue() ?? value
    }
}

/// Plain or time-synced (LRC) lyrics; the synced line under the playhead is highlighted.
struct LyricsView: View {
    @EnvironmentObject var app: AppState
    @EnvironmentObject var player: PlayerController
    @EnvironmentObject var clock: PlaybackClock
    let trackId: Int

    @State private var lyrics: Lyrics?
    @State private var lines: [(time: Double, text: String)] = []
    @State private var loading = true

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if loading {
                ProgressView().frame(maxWidth: .infinity)
            } else if !lines.isEmpty {
                let active = activeIndex
                ForEach(Array(lines.enumerated()), id: \.offset) { i, line in
                    let id = LyricsLineID(trackId: trackId, index: i)
                    Text(line.text.isEmpty ? "♪" : line.text)
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(.white)
                        .opacity(i == active ? 1 : 0.62)
                        .scaleEffect(i == active ? 1.025 : 1, anchor: .leading)
                        .animation(.easeInOut(duration: 0.25), value: i == active)
                        .onTapGesture { player.seek(to: line.time) }
                        .background {
                            if i == active {
                                GeometryReader { geo in
                                    Color.clear.preference(key: ActiveLyricsLine.self, value: .init(
                                        id: id, frame: geo.frame(in: .named("playerScroll"))
                                    ))
                                }
                            }
                        }
                        .id(id)
                }
            } else if let plain = lyrics?.plainLyrics.nonEmpty {
                Text(plain).font(.body).foregroundStyle(Color.primary.opacity(0.9))
            } else {
                EmptyHint(text: lyrics?.status == "instrumental" ? "Инструментал" : "Текста нет")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 24)
        .task(id: trackId) { await load() }
    }

    private var activeIndex: Int? {
        lines.lastIndex { $0.time <= clock.position + 0.3 }
    }

    private func load() async {
        loading = true
        let result = try? await app.api.lyrics(trackId: trackId)
        guard !Task.isCancelled else { return }
        lyrics = result
        lines = Self.parseLRC(lyrics?.syncedLyrics ?? "")
        loading = false
    }

    static func parseLRC(_ text: String) -> [(time: Double, text: String)] {
        guard let re = try? NSRegularExpression(pattern: #"\[(\d+):(\d+(?:\.\d+)?)\]"#) else { return [] }
        var out: [(time: Double, text: String)] = []
        for raw in text.components(separatedBy: .newlines) {
            let ns = raw as NSString
            let matches = re.matches(in: raw, range: NSRange(location: 0, length: ns.length))
            guard let last = matches.last else { continue }
            let body = ns.substring(from: last.range.location + last.range.length)
                .trimmingCharacters(in: .whitespaces)
            for m in matches {
                let minutes = Double(ns.substring(with: m.range(at: 1))) ?? 0
                let sec = Double(ns.substring(with: m.range(at: 2))) ?? 0
                out.append((minutes * 60 + sec, body))
            }
        }
        return out.sorted { $0.time < $1.time }
    }
}


/// Genre and file quality under the artist, faint: «Рэп · FLAC · 44,1 кГц».
/// Comes from the track's passport on the server; empty while loading or offline.
private struct TrackInfoLine: View {
    @EnvironmentObject var app: AppState
    let trackId: Int
    @State private var text = ""

    private struct Detail: Decodable { var passport: Passport? }
    private struct Passport: Decodable {
        var format: String?
        var bitrate: Int?
        var sampleRate: Int?
        var genres: [String]?
    }

    private static var cache: [Int: String] = [:]

    var body: some View {
        // a blank line keeps the layout from jumping while the text loads
        Text(text.isEmpty ? " " : text)
            .font(.caption)
            .foregroundStyle(Color.white.opacity(0.45))
            .lineLimit(1)
            .padding(.horizontal, 8)
            .task(id: trackId) {
                if let hit = Self.cache[trackId] { text = hit; return }
                text = ""
                guard let detail = try? await app.api.get("/api/tracks/\(trackId)", as: Detail.self) else { return }
                let line = Self.describe(detail.passport)
                Self.cache[trackId] = line
                text = line
            }
    }

    private static func describe(_ p: Passport?) -> String {
        guard let p else { return "" }
        var parts: [String] = []
        let genres = (p.genres ?? []).filter { !$0.isEmpty }.prefix(2)
        if !genres.isEmpty { parts.append(genres.joined(separator: ", ")) }
        if let format = p.format, !format.isEmpty {
            let lossless = ["FLAC", "WAV", "ALAC", "AIFF", "APE", "WV"].contains(format.uppercased())
            if lossless {
                parts.append(format + (p.sampleRate.map { " · " + khz($0) } ?? ""))
            } else if let bitrate = p.bitrate, bitrate > 0 {
                parts.append("\(format) · \(Int((Double(bitrate) / 1000).rounded())) кбит/с")
            } else {
                parts.append(format)
            }
        }
        return parts.joined(separator: " · ")
    }

    private static func khz(_ hz: Int) -> String {
        let k = Double(hz) / 1000
        if k.truncatingRemainder(dividingBy: 1) == 0 { return "\(Int(k)) кГц" }
        return String(format: "%.1f кГц", k).replacingOccurrences(of: ".", with: ",")
    }
}

/// ♥ in the player: a fresh like makes the heart beat and fill with scarlet.
private struct LikeChip: View {
    @EnvironmentObject var app: AppState
    @EnvironmentObject var player: PlayerController
    @State private var beat = false

    var body: some View {
        // read from AppState so an unlike (no player update follows it) redraws the heart
        let liked = player.current.map { app.favoriteTracks.contains($0.id) } ?? false
        Button {
            if liked { Haptics.tap() } else { pulse() }
            player.like()
        } label: {
            Image(systemName: liked ? "heart.fill" : "heart")
                .foregroundStyle(liked ? Theme.love : Color.white)
                .scaleEffect(beat ? 1.45 : 1)
                .shadow(color: Theme.love.opacity(beat ? 0.8 : 0), radius: 8)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
                .animation(.easeInOut(duration: 0.2), value: liked)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(liked ? "Убрать из любимых" : "В любимые")
    }

    /// Two quick beats, like a heart.
    private func pulse() {
        Haptics.heartbeat()
        let up = Animation.spring(response: 0.18, dampingFraction: 0.45)
        let down = Animation.spring(response: 0.28, dampingFraction: 0.6)
        withAnimation(up) { beat = true }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) { withAnimation(down) { beat = false } }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.36) { withAnimation(up) { beat = true } }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.52) { withAnimation(down) { beat = false } }
    }
}

/// Dark glass chips remain readable over every cover-derived background while
/// keeping the orange brand colour for active state and transport controls.
struct GlassChipStyle: ButtonStyle {
    var active = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.semibold))
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(active ? Theme.accent.opacity(0.42) : Color.black.opacity(0.24), in: Capsule())
            .overlay(Capsule().stroke(active ? Theme.accentBright.opacity(0.72) : Color.white.opacity(0.16)))
            .foregroundStyle(active ? Theme.accentBright : Color.white)
            .opacity(configuration.isPressed ? 0.7 : 1)
    }
}


/// Measure the controls first, then fit the cover and distribute remaining height
/// between sections. The banner ends above the safe area on every phone size.
/// With larger accessibility text or a short viewport, the whole player can scroll.
private struct PlayerScreenLayout: Layout {
    let viewportHeight: CGFloat

    private struct Metrics {
        let sizes: [CGSize]
        let gaps: [CGFloat]
        let height: CGFloat
    }

    private func metrics(width: CGFloat, subviews: Subviews) -> Metrics {
        let top: CGFloat = 8
        let bottom: CGFloat = 16
        let minimumGap: CGFloat = viewportHeight < 700 ? 8 : 12
        let weights: [CGFloat] = [2, 2, 0.5, 0.5, 2, 3]
        // Children: header, cover, track details, seek, transport, utilities, similar.
        var sizes = subviews.map { $0.sizeThatFits(ProposedViewSize(width: width, height: nil)) }
        let controlsHeight = sizes.enumerated().reduce(CGFloat.zero) {
            $0 + ($1.offset == 1 ? 0 : $1.element.height)
        }
        let idealCover = max(1, min(width * 0.82, width - 48, 380))
        let availableCover = viewportHeight - top - bottom - controlsHeight
            - minimumGap * CGFloat(weights.count)
        let cover = min(idealCover, max(140, availableCover))
        sizes[1] = CGSize(width: cover, height: cover)
        let contentHeight = top + bottom + controlsHeight + cover
            + minimumGap * CGFloat(weights.count)
        let height = max(viewportHeight, contentHeight)
        let extra = max(0, height - contentHeight)
        let totalWeight = weights.reduce(0, +)
        return Metrics(sizes: sizes, gaps: weights.map { minimumGap + extra * $0 / totalWeight },
                       height: height)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 390
        return CGSize(width: width, height: metrics(width: width, subviews: subviews).height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let layout = metrics(width: bounds.width, subviews: subviews)
        var y = bounds.minY + 8
        for index in subviews.indices {
            let size = layout.sizes[index]
            subviews[index].place(at: CGPoint(x: bounds.midX, y: y), anchor: .top,
                                  proposal: ProposedViewSize(size))
            y += size.height
            if index < layout.gaps.count { y += layout.gaps[index] }
        }
    }
}

/// Compact glass capsules keep the secondary row visually lighter than playback.
private struct PlayerUtilityStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .frame(width: 68, height: 44)
            .foregroundStyle(Color.white.opacity(0.8))
            .background(Color.white.opacity(configuration.isPressed ? 0.18 : 0.08), in: Capsule())
            .overlay(Capsule().stroke(Color.white.opacity(0.08)))
            .opacity(configuration.isPressed ? 0.7 : 1)
    }
}
