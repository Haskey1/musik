import AVFoundation
import SwiftUI
import UIKit

struct RecapAvailability: Decodable {
    let available: Bool
    let year: Int
}

private struct RecapPayload: Decodable {
    let year: Int
    let stats: ListeningPeriod
    let artistTrack: ListeningTrack?
}

private struct RecapClip: Decodable { let audio: Data }

private struct CachedRecapClip {
    let audio: Data
    var envelope: RecapLightEnvelope?
}

struct YearRecapBanner: View {
    @EnvironmentObject private var player: PlayerController
    let year: Int
    let animate: Bool
    @ObservedObject var radioBackdrop: RadioBackdropPresentation
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 5) {
                    Text("Твой \(String(year))")
                        .font(.display(26))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    Text("Смотреть итоги")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Theme.cream.opacity(0.84))
                }
                Spacer(minLength: 0)
                Image(systemName: "arrow.up.right")
                    .font(.system(size: 16, weight: .semibold))
                    .frame(width: 42, height: 42)
                    .background(Color.black.opacity(0.24), in: Circle())
                    .overlay(Circle().strokeBorder(.white.opacity(0.22)))
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 19)
            .padding(.vertical, 16)
            .foregroundStyle(Theme.cream)
            .background {
                ZStack {
                    MusicMist(colors: radioBackdrop.colors, animate: animate, style: .banner,
                              isPlaying: player.isPlaying, meter: player.audioMeter)
                    LinearGradient(colors: [.black.opacity(0.5), .clear],
                                   startPoint: .leading, endPoint: .trailing)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 24).strokeBorder(.white.opacity(0.15)))
            .contentShape(RoundedRectangle(cornerRadius: 24))
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
    }
}

private enum RecapPage: Int, CaseIterable {
    case intro, time, track, tracks, artist, artists, finish

    var palette: MistPalette {
        switch self {
        case .intro: return MistPalette(primary: 0.08, secondary: 0.96)
        case .time: return MistPalette(primary: 0.13, secondary: 0.05)
        case .track: return MistPalette(primary: 0.97, secondary: 0.08)
        case .tracks: return MistPalette(primary: 0.72, secondary: 0.88)
        case .artist: return MistPalette(primary: 0.49, secondary: 0.60)
        case .artists: return MistPalette(primary: 0.82, secondary: 0.55)
        case .finish: return MistPalette(primary: 0.06, secondary: 0.88)
        }
    }

    var accent: Color { Color(hue: palette.primary, saturation: 0.34, brightness: 1) }
}

struct YearRecapView: View {
    @EnvironmentObject private var app: AppState
    @EnvironmentObject private var player: PlayerController
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scene
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var recap: RecapPayload?
    @State private var error = false
    @State private var index = 0
    @State private var direction: CGFloat = 1
    @GestureState private var drag: CGFloat = 0
    @State private var progress = 0.0
    @State private var loadingClip = false
    @State private var muted = false
    @State private var paused = false
    @State private var holding = false
    @State private var restoreMusic = false
    @State private var audio: AVAudioPlayer?
    @State private var clipLight = RecapClipLighting()
    @State private var mistColors = MistPaletteTransition(target: RecapPage.intro.palette)
    @State private var clips: [Int: CachedRecapClip] = [:]

    private var pages: [RecapPage] {
        guard let recap else { return [] }
        guard !recap.stats.tracks.isEmpty else { return [.intro, .time, .finish] }
        return RecapPage.allCases.filter { page in
            switch page {
            case .artist: return recap.artistTrack != nil
            case .artists: return recap.stats.artists.count > 1
            case .tracks: return recap.stats.tracks.count > 1
            default: return true
            }
        }
    }
    private var page: RecapPage { pages.indices.contains(index) ? pages[index] : .intro }
    private var backingTrack: ListeningTrack? {
        switch page {
        case .artist, .artists: return recap?.artistTrack ?? recap?.stats.tracks.first
        case .tracks: return recap?.stats.tracks.dropFirst().first
        case .time: return recap?.stats.tracks.last
        default: return recap?.stats.tracks.first
        }
    }

    var body: some View {
        ZStack {
            MusicMist(colors: mistColors, animate: !holding && !paused, style: .recap,
                      audioActive: page != .intro && page != .finish && !muted) { active in
                clipLight.read(from: active ? audio : nil)
            }
            .ignoresSafeArea()

            if page == .time, let artist = backingTrack?.artist {
                RecapArtistBackdrop(artist: artist)
                    .ignoresSafeArea()
                    .transition(.opacity)
                    .zIndex(1)
            }

            LinearGradient(stops: [
                .init(color: Theme.background.opacity(0.62), location: 0),
                .init(color: Theme.background.opacity(0.1), location: 0.35),
                .init(color: Theme.background.opacity(0.48), location: 0.71),
                .init(color: Theme.background.opacity(0.96), location: 1),
            ], startPoint: .top, endPoint: .bottom)
            .ignoresSafeArea()
            .allowsHitTesting(false)
            .zIndex(2)

            VStack(spacing: 8) {
                header
                if let recap {
                    GeometryReader { geometry in
                        ZStack {
                            ScrollView {
                                content(recap, size: geometry.size)
                                    .frame(maxWidth: 480)
                                    .frame(minHeight: geometry.size.height)
                                    .frame(maxWidth: .infinity)
                            }
                            .scrollIndicators(.hidden)
                            .id(page)
                            .transition(reduceMotion ? .opacity : .asymmetric(
                                insertion: .offset(x: 54 * direction, y: 10).combined(with: .opacity),
                                removal: .offset(x: -42 * direction, y: -6).combined(with: .opacity)))
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .offset(x: reduceMotion ? 0 : drag * 0.48)
                        .contentShape(Rectangle())
                        .simultaneousGesture(DragGesture(minimumDistance: 18)
                            .updating($drag) { value, state, _ in
                                if abs(value.translation.width) > abs(value.translation.height) {
                                    state = value.translation.width
                                }
                            }
                            .onEnded { value in
                                if abs(value.translation.width) > max(45, abs(value.translation.height)) {
                                    move(value.translation.width < 0 ? 1 : -1)
                                }
                            })
                        .simultaneousGesture(SpatialTapGesture().onEnded { value in
                            guard page != .intro, page != .finish else { return }
                            if value.location.x < geometry.size.width * 0.24 { move(-1) }
                            if value.location.x > geometry.size.width * 0.76 { move(1) }
                        })
                    }
                    if page != .intro && page != .finish { footer }
                } else if error {
                    Spacer()
                    Text("Итоги сейчас недоступны")
                    Button("Повторить") { Task { await load() } }.buttonStyle(PrimaryButtonStyle())
                    Spacer()
                } else {
                    Spacer()
                    ProgressView()
                    Spacer()
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            .frame(maxWidth: 560)
            .zIndex(3)
        }
        .foregroundStyle(Theme.cream)
        .preferredColorScheme(.dark)
        .task {
            restoreMusic = player.isPlaying
            if restoreMusic { player.pause() }
            await load()
        }
        .task(id: page) { await fetchAudio() }
        .task(id: index) {
            while !Task.isCancelled {
                do { try await Task.sleep(nanoseconds: 100_000_000) } catch { return }
                guard page != .intro && page != .finish, !paused, !holding, scene == .active else { continue }
                if let audio, audio.duration > 0 {
                    progress = audio.isPlaying ? audio.currentTime / audio.duration : 1
                } else if !loadingClip || muted {
                    progress += 0.1 / 16
                }
                if progress >= 1 { move(1); return }
            }
        }
        .onChange(of: scene) { _ in updateAudio() }
        .onDisappear {
            audio?.stop()
            if restoreMusic { player.resume() }
        }
    }

    private var header: some View {
        VStack(spacing: 6) {
            if !pages.isEmpty {
                HStack(spacing: 5) {
                    ForEach(pages.indices, id: \.self) { i in
                        Button { select(i) } label: {
                            GeometryReader { proxy in
                                Capsule().fill(Color.white.opacity(0.23))
                                Capsule().fill(pages[i].accent)
                                    .frame(width: proxy.size.width * (i < index ? 1 : i == index ? min(progress, 1) : 0))
                            }
                            .frame(height: 4)
                            .padding(.vertical, 9)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Слайд \(i + 1)")
                    }
                }
            }
            HStack {
                Text("musik · " + (recap.map { String($0.year) } ?? "Итоги года")).font(.headline)
                Spacer()
                Button {
                    muted.toggle()
                    updateAudio()
                } label: { Image(systemName: muted ? "speaker.slash.fill" : "speaker.wave.2.fill").frame(width: 44, height: 44) }
                    .accessibilityLabel(muted ? "Включить звук" : "Выключить звук")
                Button { dismiss() } label: { Image(systemName: "xmark").frame(width: 44, height: 44) }
                    .accessibilityLabel("Закрыть итоги")
            }
            .buttonStyle(.plain)
        }
    }

    private var footer: some View {
        HStack(spacing: 10) {
            Button { move(-1) } label: { Image(systemName: "chevron.left").frame(width: 44, height: 44) }
                .accessibilityLabel("Предыдущий слайд")
            if let track = backingTrack {
                Text(track.title).font(.subheadline.weight(.semibold)).lineLimit(1)
            }
            Spacer()
            Button { paused.toggle(); updateAudio() } label: {
                Image(systemName: paused ? "play.fill" : "pause.fill").frame(width: 44, height: 44)
            }
            .accessibilityLabel(paused ? "Продолжить" : "Пауза")
            Button { move(1) } label: { Image(systemName: "chevron.right").frame(width: 44, height: 44) }
                .accessibilityLabel("Следующий слайд")
        }
        .buttonStyle(.plain)
        .modifier(RecapGlass(radius: 22))
    }

    @ViewBuilder
    private func content(_ recap: RecapPayload, size: CGSize) -> some View {
        let height = size.height
        let featureSide = max(0, min(290, height * 0.52, size.width - 16))
        VStack(spacing: 16) {
            Spacer(minLength: 8)
            switch page {
            case .intro:
                coverFan(recap.stats.tracks, side: min(106, height * 0.24))
                VStack(spacing: 0) {
                    Text("Твой").font(.title2.weight(.semibold)).foregroundStyle(page.accent)
                    Text(String(recap.year))
                        .font(.display(88))
                        .minimumScaleFactor(0.66)
                        .lineLimit(1)
                        .accessibilityAddTraits(.isHeader)
                }
                Text("У каждого года есть своё звучание")
                    .font(.title3)
                    .foregroundStyle(Theme.cream.opacity(0.86))
                Button { move(1) } label: {
                    Label("Начать", systemImage: "arrow.right").frame(minWidth: 116)
                }
                .buttonStyle(PrimaryButtonStyle())
            case .time:
                let minutes = Int(recap.stats.listenedSeconds / 60)
                Text("Музыка была рядом").font(.display(34)).accessibilityAddTraits(.isHeader)
                VStack(spacing: 3) {
                    Text(minutes.formatted())
                        .font(.display(80))
                        .monospacedDigit()
                        .minimumScaleFactor(0.45)
                        .lineLimit(1)
                        .foregroundStyle(page.accent)
                    Text("минут с музыкой").font(.title2.weight(.semibold))
                }
                .accessibilityElement(children: .combine)
                VStack(spacing: 7) {
                    Text("Прослушиваний за год · \(recap.stats.plays.formatted())").font(.headline)
                    if minutes >= 60 {
                        Text("Если включить всё подряд — \(minutes / 60) ч \(minutes % 60) мин")
                            .font(.subheadline)
                            .foregroundStyle(Theme.cream.opacity(0.80))
                    }
                }
                .padding(16)
                .frame(maxWidth: .infinity)
                .modifier(RecapGlass(radius: 22))
            case .track:
                if let track = recap.stats.tracks.first {
                    featureCard(heading: "Твой трек года", title: track.title, artist: track.artist,
                                count: track.count, trackId: track.trackId, side: featureSide)
                }
            case .artist:
                if let artist = recap.stats.artists.first, let track = recap.artistTrack {
                    featureCard(heading: "Твой артист года", title: artist.artist, count: artist.count,
                                trackId: track.trackId, side: featureSide,
                                photo: ArtistPhotos.shared.url(for: artist.artist, width: 640, api: app.api))
                }
            case .tracks:
                VStack(alignment: .leading, spacing: 13) {
                    listHeading("Твой хит-парад", subtitle: "Песни, к которым ты возвращался чаще всего.")
                    VStack(spacing: 0) {
                        ForEach(Array(recap.stats.tracks.prefix(5).enumerated()), id: \.offset) { rank, item in
                            if rank > 0 { rowDivider }
                            rankedRow(rank + 1, title: item.title, subtitle: item.artist,
                                      trackId: item.trackId, count: item.count)
                        }
                    }
                    .modifier(RecapGlass(radius: 22))
                }
            case .artists:
                VStack(alignment: .leading, spacing: 13) {
                    listHeading("Твои люди", subtitle: "Эти голоса звучали у тебя чаще других.")
                    VStack(spacing: 0) {
                        ForEach(Array(recap.stats.artists.prefix(3).enumerated()), id: \.offset) { rank, item in
                            if rank > 0 { rowDivider }
                            rankedRow(rank + 1, title: item.artist,
                                      trackId: recap.stats.tracks.first { $0.artist == item.artist }?.trackId,
                                      count: item.count, isArtist: true,
                                      photo: ArtistPhotos.shared.url(for: item.artist, width: 320, api: app.api))
                        }
                    }
                    .modifier(RecapGlass(radius: 22))
                }
            case .finish:
                summary(recap, height: height)
            }
            Spacer(minLength: 8)
        }
        .frame(maxWidth: .infinity)
        .multilineTextAlignment(.center)
        .onLongPressGesture(minimumDuration: 0.22, maximumDistance: 15, perform: {}, onPressingChanged: { active in
            holding = active
            updateAudio()
        })
    }

    private func featureCard(heading: String, title: String, artist: String? = nil, count: Int,
                             trackId: Int, side: CGFloat, photo: URL? = nil) -> some View {
        VStack(spacing: 16) {
            Text(heading).font(.title3.weight(.semibold)).foregroundStyle(page.accent)
                .accessibilityAddTraits(.isHeader)
            ArtworkView(trackId: trackId, size: 640, fallback: title, cornerRadius: 24, photo: photo)
                .frame(width: side)
                .overlay(RoundedRectangle(cornerRadius: 24).strokeBorder(.white.opacity(0.25)))
                .padding(6)
                .background(page.accent.opacity(0.15), in: RoundedRectangle(cornerRadius: 30))
                .overlay(RoundedRectangle(cornerRadius: 30).strokeBorder(.white.opacity(0.14)))
                .shadow(color: .black.opacity(0.34), radius: 18, y: 8)
                .accessibilityHidden(true)
            VStack(spacing: 4) {
                Text(title).font(.display(39)).minimumScaleFactor(0.58).lineLimit(2)
                if let artist { Text(artist).font(.headline).foregroundStyle(Theme.cream.opacity(0.80)) }
            }
            Text("Прослушиваний · \(count.formatted())")
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, 15)
                .padding(.vertical, 9)
                .modifier(RecapGlass(radius: 22))
        }
    }

    private func listHeading(_ title: String, subtitle: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.display(38)).accessibilityAddTraits(.isHeader)
            Text(subtitle).font(.subheadline).foregroundStyle(Theme.cream.opacity(0.85))
        }
        .multilineTextAlignment(.leading)
    }

    private var rowDivider: some View {
        Rectangle().fill(.white.opacity(0.10)).frame(height: 1).padding(.horizontal, 13)
    }

    private func rankedRow(_ rank: Int, title: String, subtitle: String? = nil, trackId: Int?,
                           count: Int, isArtist: Bool = false, photo: URL? = nil) -> some View {
        HStack(spacing: 10) {
            Text(rank.formatted())
                .font(.display(22)).monospacedDigit().foregroundStyle(page.accent)
                .frame(minWidth: 21)
            ArtworkView(trackId: trackId, size: 96, fallback: title, cornerRadius: isArtist ? 24 : 9, photo: photo)
                .frame(width: 44, height: 44)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.headline).lineLimit(2)
                if let subtitle {
                    Text(subtitle).font(.caption).lineLimit(1).foregroundStyle(Theme.cream.opacity(0.76))
                }
            }
            .multilineTextAlignment(.leading)
            .layoutPriority(1)
            Spacer(minLength: 0)
            Text("×" + count.formatted())
                .font(.caption.weight(.semibold)).monospacedDigit()
                .foregroundStyle(Theme.cream.opacity(0.86))
                .accessibilityLabel("Прослушиваний \(count.formatted())")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .accessibilityElement(children: .combine)
    }

    private func summary(_ recap: RecapPayload, height: CGFloat) -> some View {
        VStack(spacing: 14) {
            Text("Так звучал\nтвой \(String(recap.year))")
                .font(.display(45))
                .minimumScaleFactor(0.6)
                .accessibilityAddTraits(.isHeader)
            if let track = recap.stats.tracks.first {
                coverFan(recap.stats.tracks, side: min(103, height * 0.19))
                VStack(spacing: 6) {
                    Text("\(Int(recap.stats.listenedSeconds / 60).formatted()) минут вместе")
                        .font(.title3.bold()).foregroundStyle(page.accent)
                    Text("Трек года — \(track.title)").font(.headline).lineLimit(2)
                    if let artist = recap.stats.artists.first {
                        Text("Артист года — \(artist.artist)").font(.subheadline).lineLimit(2)
                    }
                }
                .padding(15)
                .frame(maxWidth: .infinity)
                .modifier(RecapGlass(radius: 22))
                Button("Слушать плейлист года") {
                    restoreMusic = false
                    audio?.stop()
                    player.play(["track_ids": recap.stats.tracks.map(\.trackId), "name": "Твой \(recap.year)"])
                    dismiss()
                }
                .buttonStyle(PrimaryButtonStyle())
                SwiftUI.ShareLink(item: "Мой \(recap.year) в musik · \(Int(recap.stats.listenedSeconds / 60)) мин музыки · \(track.title) — \(track.artist)") {
                    Label("Поделиться итогами", systemImage: "square.and.arrow.up")
                        .font(.subheadline.weight(.semibold))
                        .frame(minHeight: 44)
                }
            } else {
                Text("В истории пока нет треков за этот год.").foregroundStyle(Theme.cream.opacity(0.79))
            }
            Button("Смотреть снова") { select(0) }
                .font(.subheadline.weight(.semibold))
                .frame(minHeight: 44)
        }
    }

    @ViewBuilder
    private func coverFan(_ tracks: [ListeningTrack], side: CGFloat) -> some View {
        if !tracks.isEmpty {
            let covers = Array(tracks.prefix(3))
            ZStack {
                ForEach(covers.indices.reversed(), id: \.self) { i in
                    let track = covers[i]
                    let direction: CGFloat = i == 1 ? -1 : 1
                    ArtworkView(trackId: track.trackId, fallback: track.title, cornerRadius: 15)
                        .frame(width: side)
                        .overlay(RoundedRectangle(cornerRadius: 15).strokeBorder(.white.opacity(0.24)))
                        .scaleEffect(i == 0 ? 1 : 0.85)
                        .rotationEffect(.degrees(i == 0 ? 0 : Double(direction) * 12))
                        .offset(x: i == 0 ? 0 : direction * side * 0.64, y: i == 0 ? 0 : -side * 0.08)
                        .shadow(color: .black.opacity(0.44), radius: 10, y: 6)
                }
            }
            .padding(.horizontal, side * 0.66)
            .padding(.top, side * 0.13)
            .accessibilityHidden(true)
        }
    }

    private func load() async {
        error = false
        do { recap = try await app.api.get("/api/year-recap") }
        catch is CancellationError { return }
        catch { self.error = true }
    }

    private func move(_ delta: Int) { select(index + delta) }

    private func select(_ newIndex: Int) {
        guard pages.indices.contains(newIndex), index != newIndex else { return }
        direction = newIndex > index ? 1 : -1
        mistColors = mistColors.moving(to: pages[newIndex].palette)
        withAnimation(.easeInOut(duration: reduceMotion ? 0.18 : 0.42)) {
            index = newIndex
            progress = page == .finish ? 1 : 0
        }
        if page == .intro || page == .finish { updateAudio() }
        else if audio?.isPlaying == false { updateAudio() }
    }

    private func fetchAudio() async {
        loadingClip = false
        let previous = audio
        audio = nil
        clipLight.envelope = nil
        previous?.setVolume(0, fadeDuration: 0.25)
        if let previous {
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 260_000_000)
                previous.stop()
            }
        }
        guard page != .intro, page != .finish, let id = backingTrack?.trackId else { return }
        loadingClip = true
        defer { if !Task.isCancelled { loadingClip = false } }
        do {
            var clip: CachedRecapClip
            if let cached = clips[id] {
                clip = cached
            } else {
                let response: RecapClip = try await app.api.get("/api/year-recap/clips/\(id)")
                clip = CachedRecapClip(audio: response.audio)
            }
            try Task.checkCancellation()
            clips[id] = clip
            let playback = try AVAudioPlayer(data: clip.audio)
            playback.prepareToPlay()
            playback.currentTime = progress * playback.duration
            clipLight.envelope = clip.envelope
            audio = playback
            updateAudio()

            if clip.envelope == nil {
                let data = clip.audio
                let envelope = await Task.detached(priority: .utility) { RecapLightEnvelope.decode(mp3: data) }.value
                guard !Task.isCancelled, audio === playback else { return }
                clip.envelope = envelope
                clips[id] = clip
                clipLight.envelope = envelope
            }
        } catch { }
    }

    private func updateAudio() {
        guard let audio else { return }
        if paused || holding || scene != .active || page == .intro || page == .finish {
            audio.pause()
        } else if !audio.isPlaying {
            audio.volume = 0
            audio.play()
            audio.setVolume(muted ? 0 : 1, fadeDuration: 1.25)
        } else {
            audio.setVolume(muted ? 0 : 1, fadeDuration: 0.28)
        }
    }
}

private struct RecapGlass: ViewModifier {
    let radius: CGFloat

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        content
            .background(Color.black.opacity(0.28), in: shape)
            .overlay(shape.strokeBorder(.white.opacity(0.14)).allowsHitTesting(false))
    }
}

private struct RecapArtistBackdrop: View {
    private struct Portrait {
        let url: URL
        let image: UIImage
        let isCutout: Bool
    }

    @EnvironmentObject private var app: AppState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject private var photos = ArtistPhotos.shared
    @State private var portrait: Portrait?
    let artist: String

    private var photoURL: URL? { photos.fullURL(for: artist, api: app.api) }

    var body: some View {
        GeometryReader { geometry in
            if let portrait {
                Image(uiImage: portrait.image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: geometry.size.width * 0.96, height: geometry.size.height * 0.64, alignment: .top)
                    .clipped()
                    .mask {
                        LinearGradient(stops: [
                            .init(color: .clear, location: 0),
                            .init(color: .white, location: 0.17),
                            .init(color: .white, location: 0.51),
                            .init(color: .clear, location: 1),
                        ], startPoint: .top, endPoint: .bottom)
                        .mask(LinearGradient(colors: [.clear, .white, .white], startPoint: .leading, endPoint: .trailing))
                    }
                    .opacity(portrait.isCutout ? 0.78 : 0.43)
                    .padding(.top, geometry.size.height * 0.09)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    .id(portrait.url)
                    .transition(.opacity)
            }
        }
        .clipped()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .task(id: photoURL) {
            if let url = photoURL, let prepared = ArtistPortraitCutout.cached(for: url) {
                show(Portrait(url: url, image: prepared, isCutout: true))
            } else if let url = photoURL, let image = await ImageLoader.shared.image(url), !Task.isCancelled {
                let cutout = await ArtistPortraitCutout.prepare(image, for: url)
                show(Portrait(url: url, image: cutout ?? image, isCutout: cutout != nil))
            } else {
                show(nil)
            }
        }
    }

    private func show(_ next: Portrait?) {
        guard !Task.isCancelled, portrait?.url != next?.url else { return }
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.48)) { portrait = next }
    }
}

/// Only the mist samples this state, using the position of the actual audio player.
private final class RecapClipLighting {
    var envelope: RecapLightEnvelope?
    private var levels = PlaybackAudioLevels()
    private var sampledAt = ProcessInfo.processInfo.systemUptime

    func read(from clip: AVAudioPlayer?) -> MusicMist.Light {
        let now = ProcessInfo.processInfo.systemUptime
        let elapsed = Float(max(0, now - sampledAt))
        sampledAt = now
        if let clip, clip.isPlaying, let envelope {
            levels = envelope.levels(at: clip.currentTime)
        } else {
            levels = levels.easing(toward: PlaybackAudioLevels(), elapsed: elapsed)
        }
        return MusicMist.Light(glow: CGFloat(levels.level), accent: CGFloat(levels.bass))
    }
}
