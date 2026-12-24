import SwiftUI

struct NowPlayingView: View {
    let openingCover: PlayerCoverPreview?
    let openDetail: (Route) -> Void
    enum Pane: String, CaseIterable, Identifiable {
        case queue = "Дальше"
        case lyrics = "Текст"
        var id: String { rawValue }
    }

    @EnvironmentObject var app: AppState
    @EnvironmentObject var player: PlayerController
    @EnvironmentObject var offline: OfflineStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var pane: Pane = .queue
    @State private var showEqualizer = false
    @State private var coverPull = PlayerPull()
    @Environment(\.scenePhase) private var phase
    @GestureState private var draggingLyrics = false
    @State private var resumeFollow: UUID?
    @State private var lyricFollow = LyricsFollowState()

    var body: some View {
        ZStack {
            CoverBackdrop(trackId: player.current?.id, preview: matchingCover)
            if let track = player.current {
                GeometryReader { geo in
                ScrollViewReader { scroller in
                ScrollView {
                    LazyVStack(spacing: 20) {
                        PlayerScreenLayout(viewportHeight: geo.size.height) {
                            topBar(track, stacked: geo.size.width < 375 || typeSize >= .xxLarge) {
                                pane = .lyrics
                                lyricFollow.reset()
                                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.35)) {
                                    scroller.scrollTo("pane", anchor: .top)
                                }
                            } onQueue: {
                                pane = .queue
                                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.35)) {
                                    scroller.scrollTo("pane", anchor: .top)
                                }
                            }
                            ArtworkView(trackId: track.id, size: 640, fallback: track.displayTitle, cornerRadius: 28,
                                        preview: matchingCover?.image)
                                .overlay(RoundedRectangle(cornerRadius: 28).stroke(Theme.playerLabel.opacity(0.12)))
                                .shadow(color: .black.opacity(0.5), radius: 32, y: 18)
                                // shrinks only while the listener has paused; the short pause
                                // between tracks (waiting for the server) must not make it breathe
                                .scaleEffect(reduceMotion || coverActive ? 1 : 0.94)
                                .animation(reduceMotion ? nil : .spring(response: 0.38, dampingFraction: 0.9), value: coverActive)
                                .modifier(PlayerSwipe(onPull: pullCover, onPullEnd: finishPull))
                            titleBlock(track)
                            SeekBar(active: !showEqualizer).id(player.trackOccurrence)
                            transport
                            actions(track)
                            similarButton(track)
                        }
                        VStack(spacing: 14) {
                            switch pane {
                            case .queue: upNext.transition(.opacity)
                            case .lyrics: LyricsView(trackId: track.id).id(track.id).transition(.opacity)
                            }
                        }
                        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: pane)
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
                        .updating($draggingLyrics) { value, dragging, _ in
                            if abs(value.translation.height) > abs(value.translation.width) { dragging = true }
                        },
                    including: pane == .lyrics ? .all : .subviews
                )
                .onChange(of: draggingLyrics) { dragging in
                    if dragging {
                        lyricFollow.following.suspend()
                        resumeFollow = nil
                    } else if pane == .lyrics {
                        resumeFollow = UUID()
                    }
                }
                .onChange(of: pane) { _ in
                    resumeFollow = nil
                    lyricFollow.reset()
                }
                .onChange(of: player.trackOccurrence) { _ in
                    resumeFollow = nil
                    lyricFollow.reset()
                }
                .onChange(of: phase) { scene in
                    if scene != .active { coverPull.offset = 0 }
                    resumeFollow = scene == .active && pane == .lyrics && lyricFollow.following.suspended ? UUID() : nil
                }
                .onChange(of: reduceMotion) { _, reduced in
                    if reduced { coverPull.offset = 0 }
                }
                .onPreferenceChange(ActiveLyricsLine.self) { line in
                    guard let line, pane == .lyrics, line.id.trackId == track.id else { return }
                    lyricFollow.latest = line
                    guard phase == .active, !draggingLyrics else { return }
                    follow(line, in: scroller, height: geo.size.height)
                }
                .task(id: resumeFollow) {
                    guard resumeFollow != nil else { return }
                    do { try await Task.sleep(for: .seconds(3)) } catch { return }
                    guard !Task.isCancelled, pane == .lyrics, phase == .active, !draggingLyrics else { return }
                    lyricFollow.following.resume()
                    if let line = lyricFollow.latest, line.id.trackId == player.current?.id {
                        follow(line, in: scroller, height: geo.size.height, force: true)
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
        .modifier(PlayerPullOffset(pull: coverPull))
        .presentationBackground(.clear)
        .tint(Theme.playerLabel)
        .overlay(alignment: .top) { ToastView().padding(.top, 62) }
        .sheet(isPresented: $showEqualizer) { EqualizerView() }
    }

    private var matchingCover: PlayerCoverPreview? {
        guard let openingCover, let id = player.current?.id,
              openingCover.key.matchesPlayer(track: id, server: app.settings.baseURL,
                                             revision: offline.artworkRevisions[id]) else { return nil }
        return openingCover
    }

    private func pullCover(_ distance: CGFloat) {
        if !reduceMotion { coverPull.offset = min(140, distance * 0.65) }
    }

    private func finishPull(_ close: Bool) {
        if close {
            dismiss()
        } else {
            withAnimation(reduceMotion ? nil : .spring(duration: 0.28, bounce: 0.08)) {
                coverPull.offset = 0
            }
        }
    }

    private func follow(_ line: ActiveLyricsLine.Measurement, in scroller: ScrollViewProxy,
                        height: CGFloat, force: Bool = false) {
        let outside = line.frame.maxY >= height * 0.8 || line.frame.minY < 12
        guard lyricFollow.following.claim(line.id, needsCentering: force || outside) else { return }
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.32)) {
            scroller.scrollTo(line.id, anchor: .center)
        }
    }

    /// Full size while playing, loading or waiting for the next track; smaller only when paused.
    private var coverActive: Bool { player.isPlaying || player.isBuffering || player.busy }

    // MARK: Parts

    @ViewBuilder
    private func topBar(_ track: Track, stacked: Bool, onLyrics: @escaping () -> Void, onQueue: @escaping () -> Void) -> some View {
        let controls = HStack {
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
        if stacked {
            VStack(spacing: 8) {
                controls
                playerHeading(stacked: true)
                    .padding(.horizontal, 16)
            }
        } else {
            controls.overlay {
                playerHeading(stacked: false).padding(.horizontal, 110).allowsHitTesting(false)
            }
        }
    }

    private func playerHeading(stacked: Bool) -> some View {
        VStack(spacing: 2) {
            Text((player.listName ?? (player.fixed ? "Плейлист" : "Моё радио")).uppercased())
                .font(.caption.weight(.bold))
                .tracking(stacked ? 1 : 4)
                .lineLimit(stacked ? nil : 1)
            if player.offlineMode {
                Label("офлайн · с телефона", systemImage: "wifi.slash")
                    .font(.caption2)
            } else {
                Text(Labels.maturity(player.maturity))
                    .font(.caption2)
                    .foregroundStyle(Theme.playerLabel.opacity(0.8))
            }
        }
        .multilineTextAlignment(.center)
    }

    private func titleBlock(_ track: Track) -> some View {
        HStack(spacing: 12) {
            Group {
                if let artist = track.artist.nonEmpty {
                    Button { openDetail(.artist(artist)) } label: {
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
                if typeSize >= .xxLarge || reduceMotion {
                    Text(track.displayTitle).musikDisplay(20).fixedSize(horizontal: false, vertical: true)
                } else {
                    MarqueeText(text: track.displayTitle, font: .display(20), active: !showEqualizer)
                }
                let metadataLayout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0)) : AnyLayout(HStackLayout(spacing: 5))
                metadataLayout {
                    if let artist = track.artist.nonEmpty {
                        Button { openDetail(.artist(artist)) } label: {
                            Text(artist).frame(minHeight: 44).contentShape(Rectangle())
                        }
                    }
                    if !typeSize.isAccessibilitySize, track.artist.nonEmpty != nil, track.album.nonEmpty != nil {
                        Text("·")
                    }
                    if let album = track.album.nonEmpty {
                        Button { openDetail(.album(artist: track.artist, album: album)) } label: {
                            Text(album).frame(minHeight: 44).contentShape(Rectangle())
                        }
                    }
                }
                .buttonStyle(.plain)
                .font(.subheadline)
                .foregroundStyle(Theme.playerLabel.opacity(0.72))
                .lineLimit(typeSize.isAccessibilitySize ? nil : 1)
                .padding(.vertical, typeSize >= .xxLarge ? 0 : -10)
                TrackInfoLine(trackId: track.id)
                    .allowsHitTesting(false)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
        .id(track.id)
        .transition(.opacity)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: track.id)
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
                    .foregroundStyle(player.disliked ? Theme.accentBright : Theme.playerLabel)
                    .frame(minHeight: 44)
            }
            .disabled(player.busy)
            .accessibilityLabel(player.disliked ? "Снять дизлайк" : "Дизлайк и пропустить")
            Button {
                player.userNavigate(previous: true)
            } label: {
                Image(systemName: "backward.end.fill").font(.title2)
                    .frame(width: 44, height: 44)
            }
            .accessibilityLabel("Предыдущий трек")
            Button {
                player.userTogglePlayback()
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
                            .contentTransition(.symbolEffect(.replace))
                            .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: player.isPlaying)
                            .font(.system(size: 24, weight: .bold))
                            .foregroundStyle(.white)
                    }
                }
            }
            .accessibilityLabel(player.isPlaying ? "Пауза" : "Воспроизвести")
            Button {
                player.userNavigate(previous: false)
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
        .foregroundStyle(Theme.playerLabel)
    }

    /// Secondary controls sit below the five transport buttons, as in the reference.
    private func actions(_ track: Track) -> some View {
        HStack {
            Button {
                player.toggleRepeat()
            } label: {
                Image(systemName: player.repeatTrack ? "repeat.1" : "repeat")
                    .font(.title3)
                    .foregroundStyle(player.repeatTrack ? Theme.accentBright : Theme.playerLabel)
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
                        ProgressView().tint(Theme.playerLabel)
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
                .foregroundStyle(Theme.playerLabel)
            }
            .frame(maxWidth: .infinity)
            .frame(minHeight: 56)
            .background {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(Theme.glass.opacity(0.24))
                    .overlay {
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .fill(LinearGradient(colors: [Theme.accent.opacity(0.24), .clear,
                                                         Theme.accentBright.opacity(0.12)],
                                                 startPoint: .topLeading, endPoint: .bottomTrailing))
                    }
            }
            .overlay(RoundedRectangle(cornerRadius: 18).stroke(Theme.playerLabel.opacity(0.12)))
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
                    .foregroundStyle(Theme.playerLabel.opacity(0.7))
                ForEach(playlist.indices, id: \.self) { i in
                    let t = playlist[i]
                    TrackRow(track: t) {
                        guard let index = player.offlineMode ? i : t.position else { return }
                        player.jump(trackId: t.id, index: index)
                    }
                }
            } else {
                let queue = player.queue
                Text("Дальше в радио")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Theme.playerLabel.opacity(0.7))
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

// Observe the drag at the outer transform only. The queue, artwork and
// transport controls do not need to rebuild for every finger position.
@Observable private final class PlayerPull {
    var offset: CGFloat = 0
}

private struct PlayerPullOffset: ViewModifier {
    let pull: PlayerPull
    func body(content: Content) -> some View { content.offset(y: pull.offset) }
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
                    app.show("Трек отмечен. Версии появятся в «Заменах треков»")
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
        TrackRow(track: item.asTrack, reason: Labels.why(item), action: action)
    }
}

/// The seek bar: redraws with the clock without touching the rest of the screen.
/// A tap anywhere on the line jumps there; dragging scrubs, the seek happens on release.
private struct SeekBar: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var phase
    @EnvironmentObject var player: PlayerController
    @EnvironmentObject var clock: PlaybackClock
    @State private var draft: ScrubDraft?
    let active: Bool

    var body: some View {
        let moving = PlayerMotionActivity.canTick(visible: active, foreground: phase == .active,
                                                  paused: reduceMotion || !clock.isAdvancing || draft != nil)
        let occurrence = player.trackOccurrence
        VStack(spacing: 4) {
            GeometryReader { geo in
                let width = max(geo.size.width, 1)
                let dragging = draft != nil
                let thickness: CGFloat = dragging ? 8 : 5
                let knob: CGFloat = dragging ? 22 : 14
                let motion: Animation? = reduceMotion ? nil : .easeOut(duration: 0.13)
                TimelineView(.animation(minimumInterval: 1.0 / 60, paused: !moving)) { _ in
                    let fraction = draft?.fraction ?? (clock.duration > 0
                        ? clock.displayPosition(interpolate: moving) / clock.duration : 0)
                    let x = width * CGFloat(fraction)
                    ZStack(alignment: .leading) {
                        Capsule().fill(Theme.playerLabel.opacity(0.25)).frame(height: thickness)
                        Capsule().fill(Theme.accentBright).frame(width: x, height: thickness)
                        Circle()
                            .fill(Color(hex: 0xFFF4EC))
                            .frame(width: knob, height: knob)
                            .shadow(color: .black.opacity(0.3), radius: 3)
                            .animation(motion, value: dragging)
                            .offset(x: min(max(x - knob / 2, 0), max(0, width - knob)))
                    }
                    .frame(maxHeight: .infinity)
                }
                .overlay {
                    PlayerPanSurface(onLocationTap: { point in commit(point, width: width, occurrence: occurrence) },
                                     canPan: { active && phase == .active && !player.busy && clock.duration > 0 },
                                     onMotion: { _, point in
                        guard occurrence == player.trackOccurrence, !player.busy else { draft = nil; return }
                        draft = ScrubDraft(occurrence: occurrence, fraction: ScrubDraft.fraction(point: point, width: width))
                    }, onEnd: { travel, _, point in
                        defer { draft = nil }
                        guard travel != nil, draft?.occurrence == occurrence else { return }
                        commit(point, width: width, occurrence: occurrence)
                    })
                    .accessibilityHidden(true)
                }
            }
            .frame(height: 44)
            HStack {
                Text(formatTime(draft?.target(occurrence: occurrence, duration: clock.duration) ?? clock.position))
                Spacer()
                Text(formatTime(clock.duration))
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(Theme.playerLabel.opacity(0.7))
        }
        .padding(.horizontal, 24)
        .onChange(of: phase) { if $0 != .active { draft = nil } }
        .onChange(of: active) { if !$0 { draft = nil } }
    }

    private func commit(_ point: CGFloat, width: CGFloat, occurrence: Int) {
        guard active, phase == .active else { return }
        let position = ScrubDraft(occurrence: occurrence, fraction: ScrubDraft.fraction(point: point, width: width))
        if let target = position.target(occurrence: player.trackOccurrence, duration: clock.duration) {
            player.userSeek(to: target)
        }
    }
}

private final class LyricsFollowState {
    var following = LyricsFollowing<LyricsLineID>()
    var latest: ActiveLyricsLine.Measurement?

    func reset() {
        following.resume()
        latest = nil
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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @EnvironmentObject var app: AppState
    @EnvironmentObject var player: PlayerController
    @State private var activeIndex: Int?
    let trackId: Int

    @State private var lyrics: Lyrics?
    @State private var lines: [(time: Double, text: String)] = []
    @State private var loading = true
    @State private var lyricsIssue: LoadIssue?
    @State private var lyricsTrack: Int?
    @State private var retry = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if lyricsTrack == trackId, let lyricsIssue {
                Button(lyricsIssue.message + " · Повторить") { retry += 1 }
            }
            if loading || lyricsTrack != trackId {
                ProgressView().frame(maxWidth: .infinity)
            } else if !lines.isEmpty {
                let active = activeIndex
                ForEach(lines.indices, id: \.self) { i in
                    let line = lines[i]
                    let id = LyricsLineID(trackId: trackId, index: i)
                    Text(line.text.isEmpty ? "♪" : line.text)
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(Theme.playerLabel)
                        .opacity(i == active ? 1 : 0.62)
                        .scaleEffect(!reduceMotion && i == active ? 1.025 : 1, anchor: .leading)
                        .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: i == active)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                        .onTapGesture { if player.current?.id == trackId { player.userSeek(to: line.time) } }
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
            } else if lyricsIssue == nil {
                EmptyHint(text: lyrics?.status == "instrumental" ? "Инструментал" : "Текста нет")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 24)
        .task(id: [trackId, retry]) { await load() }
        .onReceive(player.clock.$position) { position in
            let index = LyricsTiming.activeIndex(in: lines, position: position)
            if activeIndex != index { activeIndex = index }
        }
    }

    private func load() async {
        let id = trackId
        if lyricsTrack != id {
            lyricsTrack = id
            lyrics = nil
            lines = []
            activeIndex = nil
            lyricsIssue = nil
        }
        loading = lyrics == nil
        let result = await loadResult { try await app.api.lyrics(trackId: id) }
        guard !Task.isCancelled, lyricsTrack == id else { return }
        loading = false
        lyricsIssue = result.loadIssue
        if let value = try? result.get() {
            lyrics = value
            lines = Self.parseLRC(value.syncedLyrics ?? "")
            activeIndex = LyricsTiming.activeIndex(in: lines, position: player.clock.position)
        }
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
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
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

    private struct Key: Hashable { let base: String; let track: Int }
    private static var cache: [Key: String] = [:]

    var body: some View {
        let key = Key(base: app.settings.baseURL, track: trackId)
        // Keep the baseline stable while loading, but allow longer descriptions to grow.
        ZStack(alignment: .topLeading) {
            Text(" ").lineLimit(2, reservesSpace: true).hidden()
            Text(text)
                .lineLimit(typeSize >= .xLarge ? nil : 2)
                .fixedSize(horizontal: false, vertical: true)
        }
            .font(.caption)
            .foregroundStyle(Theme.playerLabel.opacity(0.86))
            .shadow(color: Theme.glass.opacity(0.6), radius: 2, y: 1)
            .multilineTextAlignment(.leading)
            .opacity(text.isEmpty ? 0 : 1)
            .task(id: key) {
                if let hit = Self.cache[key] { text = hit; return }
                text = ""
                guard let detail = try? await app.api.get("/api/tracks/\(trackId)", as: Detail.self) else { return }
                guard !Task.isCancelled else { return }
                let line = Self.describe(detail.passport)
                Self.cache[key] = line
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) { text = line }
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
                parts.append("Оригинал: " + format + (p.sampleRate.map { " · " + khz($0) } ?? ""))
            } else if let bitrate = p.bitrate, bitrate > 0 {
                parts.append("\(format) · \(Int((Double(bitrate) / 1000).rounded())) кбит/с")
            } else {
                parts.append("Оригинал: " + format)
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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var phase
    @State private var pending: PendingHeart?
    @State private var pulse: UUID?
    @State private var beat = false

    var body: some View {
        let occurrence = player.trackOccurrence
        let confirmed = player.current.map { app.favoriteTracks.contains($0.id) } ?? false
        let liked = pending?.occurrence == occurrence ? pending?.requested ?? confirmed : confirmed
        Button { toggle(confirmed: confirmed, occurrence: occurrence) } label: {
            Image(systemName: liked ? "heart.fill" : "heart")
                .foregroundStyle(liked ? Theme.love : Theme.playerLabel)
                .scaleEffect(beat && !reduceMotion ? 1.16 : 1)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.16), value: liked)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(liked ? "Убрать из любимых" : "В любимые")
        .task(id: pulse) {
            guard pulse != nil, !reduceMotion else { return }
            withAnimation(.spring(response: 0.22, dampingFraction: 0.76)) { beat = true }
            do { try await Task.sleep(for: .milliseconds(125)) } catch { return }
            guard !Task.isCancelled else { return }
            withAnimation(.spring(response: 0.23, dampingFraction: 0.88)) { beat = false }
        }
        .onChange(of: occurrence) { _ in reset() }
        .onChange(of: phase) { if $0 != .active { reset() } }
        .onChange(of: reduceMotion) { _ in pulse = nil; beat = false }
        .onDisappear { reset() }
    }

    private func toggle(confirmed: Bool, occurrence: Int) {
        guard pending == nil, player.current != nil else { return }
        let request = PendingHeart(occurrence: occurrence, requested: !confirmed)
        pending = request
        guard player.like(onResult: { result in
            guard request.matches(pending, occurrence: player.trackOccurrence) else { return }
            pending = nil
            if result != request.requested { pulse = nil; beat = false }
            if result == true && request.requested { Haptics.liked() }
            if result == false && !request.requested { Haptics.tap() }
        }) else {
            pending = nil
            return
        }
        if request.requested && !reduceMotion { pulse = request.token }
    }

    private func reset() {
        pending = nil
        pulse = nil
        beat = false
    }
}

/// Adaptive glass chips remain readable over every cover-derived background while
/// keeping the orange brand colour for active state and transport controls.
struct GlassChipStyle: ButtonStyle {
    var active = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.semibold))
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(active ? Theme.accent.opacity(0.42) : Theme.glass.opacity(0.24), in: Capsule())
            .overlay(Capsule().stroke(active ? Theme.accentBright.opacity(0.72) : Theme.playerLabel.opacity(0.16)))
            .foregroundStyle(active ? Theme.accentBright : Theme.playerLabel)
            .tapTarget()
            .opacity(configuration.isPressed ? 0.7 : 1)
    }
}


/// Measure the controls first, then fit the cover and distribute remaining height
/// between sections. The banner ends above the safe area on every phone size.
/// With larger accessibility text or a short viewport, the whole player can scroll.
private struct PlayerScreenLayout: Layout {
    let viewportHeight: CGFloat

    struct Metrics {
        let sizes: [CGSize]
        let gaps: [CGFloat]
        let height: CGFloat
    }

    struct Cache {
        var width: CGFloat = 0
        var viewport: CGFloat = 0
        var layout: Metrics?
    }

    func makeCache(subviews: Subviews) -> Cache { Cache() }

    func updateCache(_ cache: inout Cache, subviews: Subviews) { cache = Cache() }

    private func metrics(width: CGFloat, subviews: Subviews, cache: inout Cache) -> Metrics {
        if cache.width == width, cache.viewport == viewportHeight, let layout = cache.layout {
            return layout
        }
        let top: CGFloat = 8
        let bottom: CGFloat = 16
        let minimumGap: CGFloat = viewportHeight < 700 ? 8 : 12
        let weights: [CGFloat] = [2, 2, 0.5, 0.5, 2, 3]
        // Children: header, cover, track details, seek, transport, utilities, similar.
        let proposal = ProposedViewSize(width: width, height: nil)
        var sizes = subviews.indices.map { index in
            index == 1 ? CGSize.zero : subviews[index].sizeThatFits(proposal)
        }
        let controlsHeight = sizes.reduce(CGFloat.zero) { $0 + $1.height }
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
        let layout = Metrics(sizes: sizes, gaps: weights.map { minimumGap + extra * $0 / totalWeight },
                             height: height)
        cache = Cache(width: width, viewport: viewportHeight, layout: layout)
        return layout
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        let width = proposal.width ?? 390
        return CGSize(width: width, height: metrics(width: width, subviews: subviews, cache: &cache).height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        let layout = metrics(width: bounds.width, subviews: subviews, cache: &cache)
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
            .foregroundStyle(Theme.playerLabel.opacity(0.8))
            .background(Theme.playerLabel.opacity(configuration.isPressed ? 0.18 : 0.08), in: Capsule())
            .overlay(Capsule().stroke(Theme.playerLabel.opacity(0.08)))
            .opacity(configuration.isPressed ? 0.7 : 1)
    }
}
