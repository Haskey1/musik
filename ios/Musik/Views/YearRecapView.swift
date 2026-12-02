import AVFoundation
import SwiftUI
import UIKit

struct RecapAvailability: Decodable {
    let available: Bool
    let year: Int
}

struct RecapPayload: Decodable {
    let year: Int
    let stats: ListeningPeriod
    let artistTrack: ListeningTrack?

    var rankedTracks: [(offset: Int, element: ListeningTrack)] {
        stats.tracks.enumerated().filter { $0.element.hasRecapMetadata }
    }

    var rankedArtists: [(offset: Int, element: ArtistCount)] {
        stats.artists.enumerated().filter {
            $0.element.count > 0 && !$0.element.artist.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    var chart: [ListeningTrack] { rankedTracks.map { $0.element } }

    var trackOfYear: ListeningTrack? {
        stats.tracks.first.flatMap { $0.hasRecapMetadata ? $0 : nil }
    }

    var artistOfYear: ArtistCount? {
        guard let first = rankedArtists.first, first.offset == 0,
              let artistTrack, artistTrack.trackId > 0, artistTrack.count > 0,
              artistTrack.artist == first.element.artist else { return nil }
        return first.element
    }

    var repeatTrack: ListeningTrack? {
        chart.first { track in
            // The artist's total covers all of their tracks, even those outside the chart.
            track.count > 1 && stats.artists.contains { $0.artist == track.artist && $0.count == track.count }
        }
    }

    var pages: [RecapPage] {
        RecapPage.allCases.filter { page in
            switch page {
            case .intro, .finish: return true
            case .time: return stats.listenedSeconds >= 1
            case .track: return trackOfYear != nil
            case .tracks: return rankedTracks.count > 1
            case .artist: return artistOfYear != nil
            case .artists: return rankedArtists.count > 1
            case .repeatTrack: return repeatTrack != nil
            }
        }
    }

    func soundtrack(for page: RecapPage) -> ListeningTrack? {
        switch page {
        case .intro, .finish: return nil
        case .time: return chart.last
        case .track: return trackOfYear
        case .tracks: return chart.dropFirst().first
        case .artist: return artistTrack
        case .artists:
            if artistOfYear != nil { return artistTrack }
            let artist = rankedArtists.first?.element.artist
            return chart.first { $0.artist == artist }
        case .repeatTrack: return repeatTrack
        }
    }
}

private extension ListeningTrack {
    var hasRecapMetadata: Bool {
        trackId > 0 && count > 0 &&
            !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            !artist.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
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

enum RecapPage: CaseIterable, Hashable {
    case intro, time, track, tracks, artist, artists, repeatTrack, finish

    var palette: MistPalette {
        switch self {
        case .intro: return MistPalette(primary: 0.08, secondary: 0.96)
        case .time: return MistPalette(primary: 0.13, secondary: 0.05)
        case .track: return MistPalette(primary: 0.97, secondary: 0.08)
        case .tracks: return MistPalette(primary: 0.72, secondary: 0.88)
        case .artist: return MistPalette(primary: 0.49, secondary: 0.60)
        case .artists: return MistPalette(primary: 0.82, secondary: 0.55)
        case .repeatTrack: return MistPalette(primary: 0.97, secondary: 0.08)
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
    @ObservedObject private var photos = ArtistPhotos.shared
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
    @State private var outgoingAudio: AVAudioPlayer?
    @State private var fadingTail = false
    @State private var clipLight = RecapClipLighting()
    @State private var mistColors = MistPaletteTransition(target: RecapPage.intro.palette)
    @State private var clips: [Int: CachedRecapClip] = [:]
    @State private var coverLayout = RecapCoverLayout()
    @State private var coverDeparture: RecapCoverDeparture?
    @State private var coverFlight: RecapCoverFlight?
    @State private var coverLightAt = Date()

    private var pages: [RecapPage] { recap?.pages ?? [] }
    private var page: RecapPage { pages.indices.contains(index) ? pages[index] : .intro }
    private var backingTrack: ListeningTrack? { recap?.soundtrack(for: page) }

    var body: some View {
        ZStack {
            GeometryReader { background in
                let origin = background.frame(in: .named(RecapCoverLayout.coordinateSpace)).origin
                MusicMist(colors: mistColors, animate: true, style: .recap,
                          audioActive: page != .intro && page != .finish && !muted,
                          cover: { mistCover(at: $0, origin: origin) }) { active in
                    clipLight.read(from: active ? audio : nil)
                }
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
                                insertion: .opacity,
                                removal: .offset(x: -17 * direction).combined(with: .opacity)))
                            if let coverFlight, let track = recap.trackOfYear, !reduceMotion {
                                RecapCoverFlightView(track: track, flight: coverFlight)
                                    .transition(.identity)
                                    .zIndex(1)
                            }
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background {
                            Color.clear.preference(
                                key: RecapCoverLayoutKey.self,
                                value: RecapCoverLayout(
                                    viewport: geometry.frame(in: .named(RecapCoverLayout.coordinateSpace))
                                )
                            )
                        }
                        .clipped()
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
        .coordinateSpace(name: RecapCoverLayout.coordinateSpace)
        .onPreferenceChange(RecapCoverLayoutKey.self) { layout in
            coverLayout = layout
            startCoverFlight(in: layout)
        }
        .foregroundStyle(Theme.cream)
        .preferredColorScheme(.dark)
        .task {
            restoreMusic = player.isPlaying
            if restoreMusic { player.pause() }
            await load()
        }
        .task(id: page) { await fetchAudio() }
        .task(id: coverFlight) {
            guard let flight = coverFlight else { return }
            do { try await Task.sleep(nanoseconds: UInt64(RecapCoverFlight.duration * 1_000_000_000)) }
            catch { return }
            if coverFlight == flight { coverFlight = nil }
        }
        .onChange(of: reduceMotion) { reduced in
            if reduced {
                coverDeparture = nil
                coverFlight = nil
            }
        }
        .task(id: index) {
            while !Task.isCancelled {
                do { try await Task.sleep(nanoseconds: 100_000_000) } catch { return }
                guard page != .intro && page != .finish, !paused, !holding, scene == .active else { continue }
                if let audio, audio.duration > 0 {
                    let remaining = audio.duration - audio.currentTime
                    if audio.isPlaying, remaining <= 1, !fadingTail {
                        fadingTail = true
                        audio.setVolume(0, fadeDuration: max(0, remaining))
                    }
                    progress = audio.isPlaying ? audio.currentTime / audio.duration : 1
                } else if !loadingClip || muted {
                    progress += 0.1 / 16
                }
                if progress >= 1 { move(1); return }
            }
        }
        .onChange(of: scene) { phase in
            if phase != .active { outgoingAudio?.stop() }
            updateAudio()
        }
        .onDisappear {
            audio?.stop()
            outgoingAudio?.stop()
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
                    if muted { outgoingAudio?.setVolume(0, fadeDuration: 0.1) }
                    updateAudio()
                } label: { Image(systemName: muted ? "speaker.slash.fill" : "speaker.wave.2.fill").frame(width: 44, height: 44) }
                    .accessibilityLabel(muted ? "Включить звук" : "Выключить звук")
                Button {
                    fadeOutAudio()
                    dismiss()
                } label: { Image(systemName: "xmark").frame(width: 44, height: 44) }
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
                Text(track.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? track.artist : track.title)
                    .font(.subheadline.weight(.semibold)).lineLimit(1)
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
        let featureSide = max(0, min(290, height * 0.52, size.width - 32))
        VStack(spacing: 16) {
            Spacer(minLength: 8)
            switch page {
            case .intro:
                coverFan(recap.chart, side: min(106, height * 0.24))
                VStack(spacing: 0) {
                    Text("Твой").font(.title2.weight(.semibold)).foregroundStyle(page.accent)
                    Text(String(recap.year))
                        .font(.display(88))
                        .minimumScaleFactor(0.66)
                        .lineLimit(1)
                        .accessibilityAddTraits(.isHeader)
                }
                .recapReveal(delay: 0.08)
                Text("У каждого года есть своё звучание")
                    .font(.title3)
                    .foregroundStyle(Theme.cream.opacity(0.86))
                    .recapReveal(delay: 0.12)
                Button { move(1) } label: {
                    Label("Начать", systemImage: "arrow.right").frame(minWidth: 116)
                }
                .buttonStyle(PrimaryButtonStyle())
                .recapReveal(delay: 0.23)
            case .time:
                let minutes = Int(recap.stats.listenedSeconds / 60)
                let value = minutes > 0 ? minutes : Int(recap.stats.listenedSeconds)
                Text("Музыка была рядом").font(.display(34)).accessibilityAddTraits(.isHeader)
                    .recapReveal()
                VStack(spacing: 3) {
                    RecapCount(value: value)
                        .font(.display(80))
                        .monospacedDigit()
                        .minimumScaleFactor(0.45)
                        .lineLimit(1)
                        .foregroundStyle(page.accent)
                    Text(minutes > 0 ? "минут с музыкой" : "секунд с музыкой")
                        .font(.title2.weight(.semibold))
                }
                .accessibilityElement(children: .combine)
                .recapReveal(delay: 0.07)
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
                .recapReveal(delay: 0.21)
            case .track:
                if let track = recap.trackOfYear {
                    featureCard(heading: "Твой трек года", title: track.title, subtitle: track.artist,
                                count: track.count) {
                        ArtworkView(trackId: track.trackId, size: 640, fallback: track.title, cornerRadius: 24)
                            .frame(width: featureSide)
                            .recapCoverFrame(for: .track)
                            .overlay(RoundedRectangle(cornerRadius: 24).strokeBorder(.white.opacity(0.25)))
                            .modifier(RecapFeatureFrame(accent: page.accent))
                            .modifier(RecapCoverDrift())
                            .modifier(RecapCoverEntrance())
                            .modifier(RecapCoverHandoff(flight: flight(for: .track)))
                    }
                }
            case .artist:
                if let artist = recap.artistOfYear, let track = recap.artistTrack {
                    featureCard(heading: "Твой артист года", title: artist.artist, count: artist.count) {
                        ArtworkView(trackId: track.trackId, size: 640, fallback: artist.artist, cornerRadius: 24,
                                    photo: photos.url(for: artist.artist, width: 640, api: app.api))
                            .frame(width: featureSide)
                            .recapCoverFrame(for: .artist)
                            .overlay(RoundedRectangle(cornerRadius: 24).strokeBorder(.white.opacity(0.25)))
                            .modifier(RecapFeatureFrame(accent: page.accent))
                            .modifier(RecapCoverDrift())
                            .modifier(RecapCoverEntrance())
                    }
                }
            case .tracks:
                let ranked = recap.rankedTracks
                VStack(alignment: .leading, spacing: 13) {
                    listHeading("Твой хит-парад", subtitle: "Песни, к которым ты возвращался чаще всего.")
                        .recapReveal()
                    VStack(spacing: 0) {
                        ForEach(ranked, id: \.offset) { rank, item in
                            if rank != ranked.first?.offset { rowDivider }
                            rankedRow(rank + 1, title: item.title, subtitle: item.artist,
                                      trackId: item.trackId, count: item.count,
                                      artworkDelay: 0.12 + Double(rank) * 0.1,
                                      sharedCover: item.trackId == recap.trackOfYear?.trackId)
                                .recapReveal(delay: 0.08 + Double(rank) * 0.085, rise: rank == 0 ? 0 : 17)
                        }
                    }
                    .modifier(RecapGlass(radius: 22))
                }
            case .artists:
                let ranked = recap.rankedArtists.prefix(3)
                VStack(alignment: .leading, spacing: 13) {
                    listHeading("Твои люди", subtitle: "Эти голоса звучали у тебя чаще других.")
                        .recapReveal()
                    VStack(spacing: 0) {
                        ForEach(ranked, id: \.offset) { rank, item in
                            if rank != ranked.first?.offset { rowDivider }
                            let cover = recap.stats.tracks.first { $0.artist == item.artist }
                                ?? (recap.artistTrack?.artist == item.artist ? recap.artistTrack : nil)
                            rankedRow(rank + 1, title: item.artist,
                                      trackId: cover?.trackId,
                                      count: item.count, isArtist: true,
                                      photo: photos.url(for: item.artist, width: 320, api: app.api),
                                      artworkDelay: 0.12 + Double(rank) * 0.13)
                                .recapReveal(delay: 0.08 + Double(rank) * 0.12, scale: 0.94)
                        }
                    }
                    .modifier(RecapGlass(radius: 22))
                }
            case .repeatTrack:
                if let track = recap.repeatTrack {
                    featureCard(heading: "Один трек на повторе", title: track.title,
                                subtitle: track.artist, count: track.count) {
                        ArtworkView(trackId: track.trackId, size: 640, fallback: track.title, cornerRadius: 24)
                            .frame(width: featureSide)
                            .recapCoverFrame(for: .repeatTrack)
                            .overlay(RoundedRectangle(cornerRadius: 24).strokeBorder(.white.opacity(0.25)))
                            .modifier(RecapFeatureFrame(accent: page.accent))
                            .modifier(RecapCoverDrift())
                            .modifier(RecapCoverEntrance(roll: -10))
                    }
                    Text("За год у этого артиста ты включал только этот трек.")
                        .font(.subheadline)
                        .recapReveal(delay: 0.24)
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

    private func featureCard<Cover: View>(heading: String, title: String, subtitle: String? = nil,
                                         count: Int, @ViewBuilder cover: () -> Cover) -> some View {
        VStack(spacing: 16) {
            Text(heading).font(.title3.weight(.semibold)).foregroundStyle(page.accent)
                .accessibilityAddTraits(.isHeader)
                .recapReveal()
            cover().accessibilityHidden(true)
            VStack(spacing: 4) {
                Text(title).font(.display(39)).minimumScaleFactor(0.58).lineLimit(2)
                if let subtitle { Text(subtitle).font(.headline).foregroundStyle(Theme.cream.opacity(0.80)) }
            }
            .recapReveal(delay: 0.15)
            Text("Прослушиваний · \(count.formatted())")
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, 15)
                .padding(.vertical, 9)
                .modifier(RecapGlass(radius: 22))
                .recapReveal(delay: 0.22)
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
                           count: Int, isArtist: Bool = false, photo: URL? = nil,
                           artworkDelay: Double, sharedCover: Bool = false) -> some View {
        HStack(spacing: 10) {
            Text(rank.formatted())
                .font(.display(22)).monospacedDigit().foregroundStyle(page.accent)
                .frame(minWidth: 21)
            if sharedCover {
                ArtworkView(trackId: trackId, size: 640, fallback: title, cornerRadius: 9)
                    .frame(width: 44, height: 44)
                    .recapCoverFrame(for: .tracks)
                    .modifier(RecapCoverHandoff(flight: flight(for: .tracks)))
                    .accessibilityHidden(true)
            } else {
                ArtworkView(trackId: trackId, size: 96, fallback: title, cornerRadius: isArtist ? 24 : 9, photo: photo)
                    .frame(width: 44, height: 44)
                    .modifier(RecapCoverEntrance(delay: artworkDelay, from: CGSize(width: -10, height: 8),
                                                 roll: -14, yaw: -42))
                    .accessibilityHidden(true)
            }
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
        let minutes = Int(recap.stats.listenedSeconds / 60)
        let time = minutes > 0 ? "\(minutes.formatted()) мин" : "\(Int(recap.stats.listenedSeconds).formatted()) сек"
        let hasTime = recap.pages.contains(.time)
        let track = recap.trackOfYear
        let artist = recap.artistOfYear
        let shareText = (["Мой \(recap.year) в musik"]
            + [hasTime ? "\(time) музыки" : nil,
               track.map { "\($0.title) — \($0.artist)" },
               artist.map { "Артист года — \($0.artist)" }].compactMap { $0 })
            .joined(separator: " · ")

        return VStack(spacing: 14) {
            Text("Так звучал\nтвой \(String(recap.year))")
                .font(.display(45))
                .minimumScaleFactor(0.6)
                .accessibilityAddTraits(.isHeader)
                .recapReveal()
            coverFan(recap.chart, side: min(103, height * 0.19))
            if hasTime || track != nil || artist != nil {
                VStack(spacing: 6) {
                    if hasTime {
                        Text("\(time) с музыкой").font(.title3.bold()).foregroundStyle(page.accent)
                    }
                    if let track {
                        Text("Трек года — \(track.title)").font(.headline).lineLimit(2)
                    }
                    if let artist {
                        Text("Артист года — \(artist.artist)").font(.subheadline).lineLimit(2)
                    }
                }
                .padding(15)
                .frame(maxWidth: .infinity)
                .modifier(RecapGlass(radius: 22))
                .recapReveal(delay: 0.13)
            }
            if !recap.chart.isEmpty {
                Button("Слушать плейлист года") {
                    restoreMusic = false
                    outgoingAudio?.stop()
                    player.play(["track_ids": recap.chart.map(\.trackId), "name": "Твой \(recap.year)"])
                    dismiss()
                }
                .buttonStyle(PrimaryButtonStyle())
                .recapReveal(delay: 0.22)
            }
            if hasTime || track != nil || artist != nil {
                SwiftUI.ShareLink(item: shareText) {
                    Label("Поделиться итогами", systemImage: "square.and.arrow.up")
                        .font(.subheadline.weight(.semibold))
                        .frame(minHeight: 44)
                }
                .recapReveal(delay: 0.27)
            }
            if recap.pages.count == 2 {
                Text("Пока мало данных для итогов года.").foregroundStyle(Theme.cream.opacity(0.79))
            }
            Button("Смотреть снова") { select(0) }
                .font(.subheadline.weight(.semibold))
                .frame(minHeight: 44)
                .recapReveal(delay: 0.32)
        }
    }

    @ViewBuilder
    private func coverFan(_ tracks: [ListeningTrack], side: CGFloat) -> some View {
        if !tracks.isEmpty {
            let covers = Array(tracks.prefix(3))
            ZStack {
                ForEach(covers.indices.reversed(), id: \.self) { i in
                    let track = covers[i]
                    let direction: CGFloat = i == 0 ? 0 : i == 1 ? -1 : 1
                    ArtworkView(trackId: track.trackId, size: i == 0 ? 640 : 256,
                                fallback: track.title, cornerRadius: 15)
                        .frame(width: side)
                        .overlay(RoundedRectangle(cornerRadius: 15).strokeBorder(.white.opacity(0.24)))
                        .scaleEffect(i == 0 ? 1 : 0.85)
                        .shadow(color: .black.opacity(0.44), radius: 10, y: 6)
                        .modifier(RecapCoverEntrance(
                            delay: 0.13 * Double(i),
                            from: CGSize(width: -direction * side * 0.12, height: 24),
                            to: CGSize(width: direction * side * 0.66, height: i == 0 ? 0 : -side * 0.08),
                            roll: Double(direction) * -9,
                            finalRoll: Double(direction) * 15,
                            yaw: i == 0 ? -19 : Double(direction) * 24
                        ))
                }
            }
            .padding(.horizontal, side * 0.66)
            .padding(.top, side * 0.13)
            .recapCoverFrame(for: page)
            .modifier(RecapCoverDrift())
            .accessibilityHidden(true)
        }
    }

    private func load() async {
        error = false
        do {
            let result: RecapPayload = try await app.api.get("/api/year-recap")
            coverLightAt = Date().addingTimeInterval(0.24)
            recap = result
        }
        catch is CancellationError { return }
        catch { self.error = true }
    }

    private func move(_ delta: Int) { select(index + delta) }

    private func select(_ newIndex: Int) {
        guard pages.indices.contains(newIndex), index != newIndex else { return }
        let next = pages[newIndex]
        let now = Date()
        coverDeparture = nil
        if !reduceMotion, (page == .track && next == .tracks) || (page == .tracks && next == .track),
           let rect = movingCoverRect(at: now) ?? coverLayout.visibleFrame(for: page) {
            coverDeparture = RecapCoverDeparture(from: rect, page: next, requestedAt: now)
        }
        coverFlight = nil
        coverLightAt = now.addingTimeInterval(0.24)
        fadeOutAudio()
        holding = false
        loadingClip = recap?.soundtrack(for: next) != nil
        direction = newIndex > index ? 1 : -1
        mistColors = mistColors.moving(to: next.palette)
        withAnimation(.easeInOut(duration: reduceMotion ? 0.18 : 0.42)) {
            index = newIndex
            progress = next == .finish ? 1 : 0
        }
        startCoverFlight(in: coverLayout)
    }

    private func startCoverFlight(in layout: RecapCoverLayout) {
        guard let departure = coverDeparture, departure.page == page,
              let destination = layout.visibleFrame(for: page) else { return }
        coverDeparture = nil
        if let flight = departure.flight(to: destination, at: Date()) {
            coverFlight = flight
            coverLightAt = flight.startedAt.addingTimeInterval(RecapCoverFlight.duration - 0.13)
        }
    }

    private func flight(for page: RecapPage) -> RecapCoverFlight? {
        coverFlight?.page == page ? coverFlight : nil
    }

    private func movingCoverRect(at date: Date) -> CGRect? {
        guard let flight = flight(for: page), flight.progress(at: date) < 1 else { return nil }
        return flight.rect(at: date)
    }

    private func mistCover(at date: Date, origin: CGPoint) -> MusicMist.Cover? {
        let earlier = date.addingTimeInterval(-0.09)
        let rect: CGRect
        let previous: CGRect
        if let moving = movingCoverRect(at: date), let flight = flight(for: page) {
            rect = moving
            previous = flight.rect(at: earlier)
        } else if let settled = coverLayout.visibleFrame(for: page) {
            func frame(at time: Date) -> CGRect {
                let drift = reduceMotion || page == .tracks ? .zero : RecapCoverDrift.offset(at: time)
                return settled.offsetBy(dx: drift.width, dy: drift.height)
            }
            rect = frame(at: date)
            previous = frame(at: earlier)
        } else {
            return nil
        }
        let arrival = reduceMotion ? 1 : min(1, max(0, date.timeIntervalSince(coverLightAt) / 0.46))
        return MusicMist.Cover(
            rect: rect.offsetBy(dx: -origin.x, dy: -origin.y),
            displacement: CGVector(dx: rect.midX - previous.midX, dy: rect.midY - previous.midY),
            halo: CGFloat(arrival * arrival * (3 - 2 * arrival))
        )
    }

    private func fadeOutAudio() {
        guard let previous = audio else { return }
        audio = nil
        clipLight.envelope = nil
        fadingTail = false
        guard previous.isPlaying else {
            previous.stop()
            return
        }
        outgoingAudio?.stop()
        outgoingAudio = previous
        previous.setVolume(0, fadeDuration: 0.25)
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 260_000_000)
            previous.stop()
            if outgoingAudio === previous { outgoingAudio = nil }
        }
    }

    private func fetchAudio() async {
        guard !Task.isCancelled, let id = backingTrack?.trackId else { return }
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

            loadingClip = false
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
            fadingTail = false
            audio.volume = 0
            if audio.play() {
                let remaining = audio.duration - audio.currentTime
                audio.setVolume(muted ? 0 : 1, fadeDuration: min(0.45, remaining * 0.25))
            } else {
                self.audio = nil
                clipLight.envelope = nil
            }
        } else if !fadingTail || muted {
            audio.setVolume(muted ? 0 : 1, fadeDuration: 0.28)
        }
    }
}

private struct RecapCoverEntrance: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var entered = false
    var delay: Double = 0
    var from = CGSize(width: 0, height: 24)
    var to = CGSize.zero
    var roll: Double = -7
    var finalRoll: Double = 0
    var yaw: Double = -30

    func body(content: Content) -> some View {
        let visible = entered || reduceMotion
        content
            .scaleEffect(visible ? 1 : 0.72)
            .rotation3DEffect(.degrees(visible ? 0 : yaw), axis: (x: 0, y: 1, z: 0), perspective: 0.4)
            .rotationEffect(.degrees(visible ? finalRoll : roll))
            .offset(visible ? to : from)
            .opacity(visible ? 1 : 0)
            .onAppear {
                withAnimation(.timingCurve(0.18, 0.75, 0.22, 1, duration: 0.78).delay(delay)) {
                    entered = true
                }
            }
    }
}

private struct RecapReveal: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var visible = false
    let delay: Double
    let rise: CGFloat
    let scale: CGFloat

    func body(content: Content) -> some View {
        let shown = visible || reduceMotion
        content
            .scaleEffect(shown ? 1 : scale)
            .offset(y: shown ? 0 : rise)
            .opacity(shown ? 1 : 0)
            .onAppear {
                withAnimation(.timingCurve(0.18, 0.75, 0.22, 1, duration: 0.59).delay(delay)) {
                    visible = true
                }
            }
    }
}

private extension View {
    func recapReveal(delay: Double = 0, rise: CGFloat = 17, scale: CGFloat = 1) -> some View {
        modifier(RecapReveal(delay: delay, rise: rise, scale: scale))
    }
}

private struct RecapCount: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var appeared = false
    let value: Int

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .modifier(RecapCountLabel(value: appeared || reduceMotion ? Double(value) : 0))
            .accessibilityLabel(value.formatted())
            .onAppear {
                withAnimation(.easeOut(duration: 0.85).delay(0.1)) { appeared = true }
            }
    }
}

private struct RecapCountLabel: AnimatableModifier {
    var value: Double
    var animatableData: Double {
        get { value }
        set { value = newValue }
    }

    func body(content: Content) -> some View { Text(Int(value.rounded()).formatted()) }
}

private struct RecapFeatureFrame: ViewModifier {
    let accent: Color

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 30)
        content
            .padding(6)
            .background(accent.opacity(0.15), in: shape)
            .overlay(shape.strokeBorder(.white.opacity(0.14)))
            .shadow(color: .black.opacity(0.34), radius: 18, y: 8)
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
