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
    var story: RecapStory? = nil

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
        if let story { return storyPages(story) }
        return RecapPage.allCases.filter { page in
            switch page {
            case .intro, .finish: return true
            case .time: return stats.listenedSeconds >= 1
            case .track: return trackOfYear != nil
            case .tracks: return rankedTracks.count > 1
            case .artist: return artistOfYear != nil
            case .artists: return rankedArtists.count > 1
            case .repeatTrack: return repeatTrack != nil
            default: return false
            }
        }
    }

    func soundtrack(for page: RecapPage) -> ListeningTrack? {
        if let story { return storyMusic(page, story).first }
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
        default: return nil
        }
    }
}

extension ListeningTrack {
    var hasRecapMetadata: Bool {
        trackId > 0 && count > 0 &&
            !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            !artist.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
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

    case welcome, first, world, streak, clock, day, pulse, dna, character
    case surprise, secondChance, companion, discoveries, album, months, goodbye

    var palette: MistPalette {
        switch self {
        case .welcome, .first, .day: return MistPalette(primary: 0.1, secondary: 0.02)
        case .world, .clock, .dna: return MistPalette(primary: 0.61, secondary: 0.85)
        case .streak, .discoveries, .months: return MistPalette(primary: 0.45, secondary: 0.59)
        case .pulse, .surprise, .secondChance: return MistPalette(primary: 0.96, secondary: 0.72)
        case .character, .album, .companion: return MistPalette(primary: 0.76, secondary: 0.03)
        case .goodbye: return MistPalette(primary: 0.065, secondary: 0.94)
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

// Only the active segment subscribes to ticks. The story changes at chapter boundaries.
private final class RecapMeter: ObservableObject {
    @Published var value = 0.0
}

private struct RecapActiveSegment: View {
    @ObservedObject var meter: RecapMeter
    let accent: Color

    var body: some View {
        Capsule().fill(Color.white.opacity(0.23))
            .overlay {
                Capsule().fill(accent)
                    .scaleEffect(x: meter.value, y: 1, anchor: .leading)
            }
    }
}

private struct RecapSwipe: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @GestureState private var drag: CGFloat = 0
    let onMove: (Int) -> Void

    func body(content: Content) -> some View {
        content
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
                        onMove(value.translation.width < 0 ? 1 : -1)
                    }
                })
    }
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
    private struct ShareItem: Identifiable {
        let id = UUID()
        let image: UIImage
    }
    @State private var poster: ShareItem?
    @State private var resumeStory = false
    @State private var index = 0
    @State private var direction: CGFloat = 1
    @State private var meter = RecapMeter()
    @State private var monthIndex = 0
    @StateObject private var soundtrack = RecapSoundtrack()
    @State private var muted = false
    @State private var paused = false
    @GestureState private var holding = false
    @State private var restoreMusic = false
    @State private var clipLight = RecapClipLighting()
    @State private var mistColors = MistPaletteTransition(target: RecapPage.intro.palette)
    @State private var coverLayout = RecapCoverLayout()
    @State private var coverDeparture: RecapCoverDeparture?
    @State private var coverFlight: RecapCoverFlight?
    @State private var coverLightAt = Date()

    @State private var calendarDays: [Int] = []
    @State private var pages: [RecapPage] = []
    private var page: RecapPage { pages.indices.contains(index) ? pages[index] : .intro }
    private var months: [RecapStory.Month] { recap?.story?.months ?? [] }
    private var backingTrack: ListeningTrack? {
        if page == .months && months.indices.contains(monthIndex) { return months[monthIndex].track }
        return recap?.soundtrack(for: page)
    }
    private var duration: Double {
        switch page {
        case .months: return Double(months.count) * 5
        case .world: return 10
        case .welcome: return 14
        case .finish: return 16
        case .artist, .track, .tracks, .artists: return 11
        default: return 9
        }
    }
    private var audioPlan: RecapAudioPlan {
        RecapAudioPlan(playlist: playlist,
                       monthTrack: page == .months ? backingTrack?.trackId : nil,
                       ending: page == .goodbye || (page == .finish && recap?.story == nil))
    }

    private var playlist: [Int] {
        guard let recap, page != .goodbye, recap.story != nil || page != .intro else { return [] }
        var result: [Int] = []
        for p in pages.dropFirst(index) {
            let tracks = recap.story.map { recap.storyMusic(p, $0) } ?? [recap.soundtrack(for: p)].compactMap { $0 }
            for track in tracks.dropFirst(p == page ? monthIndex : 0) where !result.contains(track.trackId) {
                result.append(track.trackId)
                if result.count == 4 { return result }
            }
        }
        return result
    }

    var body: some View {
        ZStack {
            GeometryReader { background in
                let origin = background.frame(in: .named(RecapCoverLayout.coordinateSpace)).origin
                MusicMist(colors: mistColors, animate: !paused && !holding && scene == .active, style: .recap,
                          audioActive: !muted && !paused && !holding,
                          cover: { mistCover(at: $0, origin: origin) }) { active in
                    clipLight.envelope = soundtrack.envelope
                    return clipLight.read(from: active ? soundtrack.current : nil)
                }
            }
            .ignoresSafeArea()

            if page == .world, let story = recap?.story {
                RecapMosaic(tracks: mosaicTracks(story))
                    .ignoresSafeArea()
                    .transition(.opacity)
                    .zIndex(1)
            } else if [RecapPage.dna, .surprise, .character, .welcome, .album, .track, .artist,
                       .first, .day, .companion, .finish, .goodbye, .intro, .time].contains(page) {
                let illustrated = page
                RecapTimeline { time in
                    RecapIllustration(page: illustrated, time: time)
                }
                .id(illustrated).ignoresSafeArea().transition(.opacity).zIndex(1)
            }

            if (page == .time || page == .months), let artist = backingTrack?.artist {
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
                        .modifier(RecapSwipe(onMove: move))
                        .simultaneousGesture(SpatialTapGesture().onEnded { value in
                            guard page != .intro, page != .finish, page != .goodbye else { return }
                            if page == .months {
                                stepMonth(value.location.x < geometry.size.width * 0.24 ? -1 : 1)
                                return
                            }
                            if value.location.x < geometry.size.width * 0.24 { move(-1) }
                            if value.location.x > geometry.size.width * 0.76 { move(1) }
                        })
                    }
                    if page != .intro && page != .goodbye && (page != .finish || recap.story != nil) { footer }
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
        .sheet(item: $poster, onDismiss: {
            if resumeStory { paused = false; updateAudio() }
        }) { item in
            RecapShareSheet(image: item.image)
        }
        .environment(\.recapPaused, paused || holding || scene != .active)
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
        .task(id: recap == nil ? nil : page) {
            guard let recap, pages.indices.contains(index + 1) else { return }
            let upcoming = pages[index + 1]
            // Defer speculative work until the current transition is over.
            do { try await Task.sleep(nanoseconds: 650_000_000) } catch { return }
            await warmArtwork(for: upcoming, recap: recap)
        }
        .task(id: audioPlan) {
            guard !Task.isCancelled else { return }
            updateAudio()
            soundtrack.plan(audioPlan, api: app.api)
        }
        .task {
            while !Task.isCancelled {
                soundtrack.tick()
                do { try await Task.sleep(nanoseconds: 33_333_333) } catch { return }
            }
        }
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
                guard page != .intro, page != .goodbye, page != .finish || recap?.story != nil,
                      !paused, !holding, scene == .active else { continue }
                let next = meter.value + 0.1 / max(0.1, duration)
                if next >= 1 { move(1); return }
                meter.value = next
                if page == .months {
                    let target = Int(next * Double(months.count))
                    if target != monthIndex, months.indices.contains(target) {
                        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.7)) { monthIndex = target }
                    }
                }
            }
        }
        .onChange(of: scene) { _ in updateAudio() }
        .onChange(of: holding) { _ in updateAudio() }
        .onChange(of: monthIndex) { i in
            if page == .months { mistColors = mistColors.moving(to: monthPalette(i)) }
        }
        .onDisappear {
            soundtrack.stop()
            if restoreMusic { player.resume() }
        }
    }

    private var header: some View {
        VStack(spacing: 6) {
            if !pages.isEmpty {
                HStack(spacing: 5) {
                    ForEach(pages.indices, id: \.self) { i in
                        Button { select(i) } label: {
                            Group {
                                if i == index {
                                    RecapActiveSegment(meter: meter, accent: pages[i].accent)
                                } else {
                                    Capsule().fill(i < index ? pages[i].accent : Color.white.opacity(0.23))
                                }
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
                Button {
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
                if recap.story != nil {
                    detail("Я хотел сделать место, где всегда звучит любимая музыка.", delay: 0.65)
                    detail("А потом здесь появились вы.", delay: 1.9)
                } else {
                    detail("У каждого года есть своё звучание.", delay: 0.12)
                }
                Button { move(1) } label: {
                    Label("Начать", systemImage: "arrow.right").frame(minWidth: 116)
                }
                .buttonStyle(PrimaryButtonStyle())
                .recapReveal(delay: recap.story == nil ? 0.23 : 2.45)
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
                                      artworkDelay: 0.12 + Double(max(0, ranked.count - rank - 1)) * 0.68,
                                      sharedCover: item.trackId == recap.trackOfYear?.trackId)
                                .recapReveal(delay: 0.08 + Double(max(0, ranked.count - rank - 1)) * 0.68, rise: rank == 0 ? 0 : 17)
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
                                      artworkDelay: 0.12 + Double(rank) * 0.8)
                                .recapReveal(delay: 0.08 + Double(rank) * 0.8, scale: 0.94)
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
            default:
                if let story = recap.story { storyCard(story, side: featureSide) }
            }
            Spacer(minLength: 8)
        }
        .frame(maxWidth: .infinity)
        .multilineTextAlignment(.center)
        .simultaneousGesture(
            LongPressGesture(minimumDuration: 0.45, maximumDistance: 10)
                .sequenced(before: DragGesture(minimumDistance: 0))
                .updating($holding) { phase, state, _ in
                    if case .second(true, _) = phase { state = true }
                }
        )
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
            HStack(spacing: 1) { Text("×"); RecapCount(value: count) }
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
                    soundtrack.stop()
                    player.play(["track_ids": recap.chart.map(\.trackId), "name": "Твой \(recap.year)"])
                    dismiss()
                }
                .buttonStyle(PrimaryButtonStyle())
                .recapReveal(delay: 0.22)
            }
            if hasTime || track != nil || artist != nil {
                if let story = recap.story {
                    if let character = story.character { Text(character.name).font(.title3.bold()) }
                    if !story.album.isEmpty { Text("Альбом года — \(story.album)").lineLimit(2) }
                    Text("Разных треков · \(story.tracks)").font(.subheadline)
                    Button {
                        let renderer = ImageRenderer(content: RecapPoster(recap: recap))
                        renderer.scale = 3
                        guard let image = renderer.uiImage else { return }
                        resumeStory = !paused
                        paused = true
                        updateAudio()
                        poster = ShareItem(image: image)
                    } label: {
                        Label("Сохранить или поделиться", systemImage: "square.and.arrow.up")
                            .font(.headline).frame(minHeight: 44)
                    }
                } else {
                    SwiftUI.ShareLink(item: shareText) {
                        Label("Поделиться итогами", systemImage: "square.and.arrow.up")
                            .font(.subheadline.weight(.semibold))
                            .frame(minHeight: 44)
                    }
                    .recapReveal(delay: 0.27)
                }
            }
            if recap.pages.count == 2 {
                Text("Пока мало данных для итогов года.").foregroundStyle(Theme.cream.opacity(0.79))
            }
            Button("Смотреть снова") { paused = false; select(0) }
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
            .modifier(RecapCoverDrift())
            .padding(.horizontal, side * 0.66)
            .padding(.top, side * 0.13)
            .recapCoverFrame(for: page)
            .modifier(RecapCoverDrift())
            .accessibilityHidden(true)
        }
    }

    @MainActor
    private func warmArtwork(for next: RecapPage, recap: RecapPayload) async {
        let covers: [(Int, Int)]
        switch next {
        case .world:
            guard let story = recap.story else { return }
            covers = mosaicTracks(story).map { ($0.trackId, 256) }
        case .discoveries:
            covers = (recap.story?.radio ?? []).map { ($0.trackId, 256) }
        case .tracks:
            covers = recap.chart.enumerated().map { ($0.element.trackId, $0.offset == 0 ? 640 : 96) }
        case .first, .day, .album, .surprise, .secondChance, .companion, .track, .repeatTrack:
            guard let track = recap.soundtrack(for: next) else { return }
            covers = [(track.trackId, 640)]
        default: return
        }
        for (id, width) in covers {
            guard !Task.isCancelled else { return }
            if OfflineStore.shared.isSaved(id), await OfflineStore.savedArtwork(id, size: width) != nil { continue }
            guard !Task.isCancelled, let url = app.api.artworkURL(trackId: id, width: width) else { continue }
            _ = await ImageLoader.shared.image(url)
        }
    }

    private func load() async {
        error = false
        do {
            let result: RecapPayload = try await app.api.get("/api/year-recap")
            coverLightAt = Date().addingTimeInterval(0.24)
            let chapters = result.pages
            if chapters.contains(.streak), let story = result.story {
                let dates = story.days, streak = story.streak, end = story.streakEnd
                calendarDays = await Task.detached(priority: .utility) {
                    RecapCalendar.cells(dates: dates, streak: streak, endDate: end)
                }.value
            }
            guard !Task.isCancelled else { return }
            pages = chapters
            recap = result
        }
        catch is CancellationError { return }
        catch { self.error = true }
    }

    private func stepMonth(_ delta: Int) {
        let target = monthIndex + delta
        guard months.indices.contains(target) else { move(delta); return }
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.35)) {
            monthIndex = target
            meter.value = Double(target) / Double(months.count)
        }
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
        if next == .goodbye || next == .intro { paused = false }
        updateAudio()
        if [RecapPage.first, .track, .artist, .surprise, .goodbye].contains(next) { UIImpactFeedbackGenerator(style: .soft).impactOccurred() }
        direction = newIndex > index ? 1 : -1
        mistColors = mistColors.moving(to: next == .months ? monthPalette(0) : next == .clock ? clockPalette : next.palette)
        withAnimation(.easeInOut(duration: reduceMotion ? 0.18 : 0.42)) {
            index = newIndex
            monthIndex = 0
            meter.value = next == .goodbye || (next == .finish && recap?.story == nil) ? 1 : 0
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

    private func updateAudio() {
        soundtrack.update(paused: paused || holding || scene != .active, muted: muted)
    }

    private func monthPalette(_ i: Int) -> MistPalette {
        let hue = Double(i % 5) * 0.19
        return MistPalette(primary: hue, secondary: hue + 0.16)
    }

    private var clockPalette: MistPalette {
        switch recap?.story?.peak ?? 0 {
        case 6..<12: return MistPalette(primary: 0.12, secondary: 0.04)
        case 12..<18: return MistPalette(primary: 0.52, secondary: 0.37)
        case 18..<24: return MistPalette(primary: 0.04, secondary: 0.86)
        default: return .init(primary: 0.66, secondary: 0.75)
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
                withAnimation(.timingCurve(0.28, 0.48, 0.25, 1, duration: 0.86).delay(delay)) {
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
                withAnimation(.easeOut(duration: 2.2).delay(0.3)) { appeared = true }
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

private extension YearRecapView {
    func headline(_ text: String) -> some View {
        Text(text).font(.display(36)).lineLimit(3).minimumScaleFactor(0.7)
            .accessibilityAddTraits(.isHeader).recapReveal()
    }

    func detail(_ text: String, delay: Double = 0.32) -> some View {
        Text(text).font(.title3).foregroundStyle(Theme.cream.opacity(0.88))
            .fixedSize(horizontal: false, vertical: true).recapReveal(delay: delay)
    }

    func number(_ n: Int, caption: String) -> some View {
        VStack(spacing: 4) {
            RecapCount(value: n).font(.display(68)).monospacedDigit()
                .lineLimit(1).minimumScaleFactor(0.55).foregroundStyle(page.accent)
            Text(caption).font(.headline)
        }.recapReveal(delay: 0.12, scale: 0.9)
    }

    func storyCover(_ track: ListeningTrack, side: CGFloat, artist: Bool = false) -> some View {
        ArtworkView(trackId: track.trackId, size: 640, fallback: track.title, cornerRadius: 24,
                    photo: artist ? photos.url(for: track.artist, width: 640, api: app.api) : nil)
            .frame(width: min(224, side))
            .recapCoverFrame(for: page)
            .modifier(RecapFeatureFrame(accent: page.accent))
            .modifier(RecapCoverDrift())
            .modifier(RecapCoverEntrance())
    }

    @ViewBuilder
    func storyCard(_ s: RecapStory, side: CGFloat) -> some View {
        switch page {
        case .welcome:
            if let c = s.together {
                headline("С \(RecapStory.date(c.since, year: true))\nмы здесь вместе")
                number(c.plays, caption: "прослушиваний в Musik")
                detail("Вместе мы слушали музыку \(c.hours.formatted()) ч. Сейчас в каталоге — \(c.tracks.formatted()) треков.", delay: 1)
            } else {
                headline("Теперь у каждого здесь своя музыка")
            }
            detail("Кажется, получилось что-то своё.", delay: 4.6)
            Text("А теперь — о тебе.").font(.title.bold()).recapReveal(delay: 7.3)
        case .first, .surprise, .secondChance, .companion:
            if let t = backingTrack {
                headline(songHeading)
                storyCover(t, side: side)
                Text(t.title).font(.title.bold()).lineLimit(2).minimumScaleFactor(0.7).recapReveal(delay: 0.15)
                Text(t.artist).font(.headline).foregroundStyle(page.accent).recapReveal(delay: 0.22)
                songMessage(s, track: t)
            }
        case .world:
            Color.clear.frame(height: min(185, side * 0.6))
            VStack(spacing: 12) {
                headline("Твой музыкальный мир")
                number(s.tracks, caption: "разных треков")
                detail("Исполнителей — \(s.artists.formatted()). Треков, которые ты включал снова, — \(s.tracks - s.singles).", delay: 1.6)
            }
            .padding(18)
            .background(.black.opacity(0.58), in: RoundedRectangle(cornerRadius: 28))
            .recapReveal(delay: 1.2, rise: 35, scale: 0.9)
        case .streak:
            headline("Ни дня без музыки")
            RecapCalendar(days: calendarDays, accent: page.accent)
            number(s.streak, caption: "дней подряд")
            if let end = s.days.firstIndex(of: s.streakEnd), end + 1 >= s.streak {
                detail("С \(RecapStory.date(s.days[end+1-s.streak])) по \(RecapStory.date(s.streakEnd)) музыка звучала каждый день.")
            }
        case .clock:
            headline("Твоё время")
            Text(String(format: "%02d:00", s.peak)).font(.display(76)).monospacedDigit().recapReveal(delay: 0.1)
            RecapHours(story: s, accent: page.accent)
            detail("Чаще всего ты включал музыку в этот час. Доля прослушиваний \(s.daypart.name) — \(s.daypart.percentage)%.")
            Text("Время московское").font(.caption).opacity(0.7)
        case .day:
            headline("Самый музыкальный день")
            if let track = s.dayTrack { storyCover(track, side: side * 0.72) }
            Text(RecapStory.date(s.bestDay)).font(.display(43)).foregroundStyle(page.accent).recapReveal(delay: 0.12)
            detail("\(s.daySeconds / 3600) ч \(s.daySeconds / 60 % 60) мин музыки · \(s.dayPlays) прослушиваний")
            detail("Помнишь, что было в тот день?", delay: 1.4)
        case .pulse:
            headline("Твой музыкальный пульс")
            RecapTimeline { seconds in
                let beat = seconds * Double(s.tempo) / 60
                let phase = reduceMotion ? 0 : beat - floor(beat)
                ZStack {
                    ForEach(0..<4) { n in
                        Circle().stroke(page.accent.opacity(0.55 - Double(n)*0.1), lineWidth: 2)
                            .scaleEffect(0.63 + 0.1 * Double(n) + 0.06 * exp(-6 * phase))
                    }
                    number(s.tempo, caption: "BPM")
                }.frame(width: min(side, 260), height: min(side, 260))
            }
            detail("Это медианный темп твоей музыки, в ударах в минуту.")
            if let minor = s.minorPercent { detail("Минор звучал в \(minor)% прослушиваний с известным ладом.", delay: 1) }
        case .dna:
            headline("Твоя музыкальная ДНК")
            ForEach(Array((s.genres ?? []).enumerated()), id: \.offset) { i, name in
                Text(name).font(.display(35)).lineLimit(2).minimumScaleFactor(0.6)
                    .padding(16).frame(maxWidth: .infinity)
                    .background(Capsule().fill(Color(hue: 0.51 + Double(i)*0.14, saturation: 0.7, brightness: 0.84).opacity(0.36)))
                    .rotationEffect(.degrees(reduceMotion ? 0 : Double(i-1)*4))
                    .recapReveal(delay: 0.55 + 0.82 * Double(i))
            }
            detail("Эти жанры встречались чаще всего среди треков с жанровыми тегами.", delay: 3)
            if let t = s.typical { detail("Ближе всего к твоему привычному звучанию — «\(t.title)».", delay: 4.1) }
        case .character:
            if let c = s.character {
                Text("Твой музыкальный характер").font(.headline).foregroundStyle(page.accent)
                coverFan(recap?.chart ?? [], side: min(92, side * 0.4))
                headline(c.name).recapReveal(delay: 0.9, rise: 28, scale: 0.7)
                detail(c.reason, delay: 2.2)
            }
        case .discoveries:
            headline("Нашли вместе")
            RecapCarousel(tracks: s.radio ?? [], side: min(146, side * 0.58))
            number(s.discoveries, caption: "из радио в избранное")
            detail("Эти треки впервые прозвучали у тебя в радио Musik, а потом ты сохранил их.")
            detail("Кажется, мы начинаем понимать друг друга.", delay: 1.4)
        case .album:
            Text("Твой альбом года").font(.headline).foregroundStyle(page.accent)
            if let t = s.albumTrack { storyCover(t, side: side) }
            headline(s.album)
            detail(s.albumArtist)
            detail("Прослушиваний — \(s.albumPlays) · разных треков — \(s.albumTracks)", delay: 0.6)
        case .months:
            Text("Кто звучал чаще всего").font(.headline)
            if months.indices.contains(monthIndex) {
                let m = months[monthIndex]
                VStack(spacing: 18) {
                    if (1...12).contains(m.month) {
                        Text(RecapStory.monthNames[m.month-1]).font(.title2.bold()).foregroundStyle(page.accent)
                    }
                    storyCover(m.track, side: side, artist: true)
                    headline(m.track.artist)
                    Text("Прослушиваний · \(m.plays)").font(.headline)
                }.id(monthIndex).transition(.opacity)
                HStack {
                    ForEach(months.indices, id: \.self) { i in
                        Circle().fill(i == monthIndex ? page.accent : .white.opacity(0.24)).frame(width: 8, height: 8)
                    }
                }
            }
        case .goodbye:
            RecapTimeline { seconds in
                let glow = 0.5 + 0.5 * sin(seconds * 1.25)
                Text("musik").font(.display(49)).foregroundStyle(page.accent)
                    .shadow(color: page.accent.opacity(0.55 + 0.45 * glow), radius: 12 + 19 * glow)
                    .scaleEffect(0.97 + 0.06 * glow)
            }
            detail("Я начинал делать Musik для себя.", delay: 0.4)
            detail("А в какой-то момент понял, что делаю его уже для нас.", delay: 1.8)
            Text("И это, пожалуй, мой любимый итог года.").font(.title2.bold()).recapReveal(delay: 3.4)
            Button("К моей карточке") { paused = true; move(-1) }.buttonStyle(PrimaryButtonStyle()).recapReveal(delay: 4)
            Button("Смотреть снова") { paused = false; select(0) }.padding()
        default: EmptyView()
        }
    }

    var songHeading: String {
        switch page {
        case .first: return "Помнишь, с чего всё началось?"
        case .surprise: return "Неожиданная любовь"
        case .secondChance: return "Любовь не с первого раза"
        default: return "Остался с тобой"
        }
    }

    @ViewBuilder
    func songMessage(_ s: RecapStory, track: ListeningTrack) -> some View {
        switch page {
        case .first:
            detail("\(RecapStory.date(s.firstAt)), \(s.firstAt.suffix(5)) МСК. Первый трек в твоих итогах.")
        case .surprise:
            detail("По звучанию этот трек далеко от того, что ты слушаешь обычно. И всё же он тебе приглянулся.")
            Text("Прослушиваний · \(track.count)").font(.headline)
        case .secondChance:
            detail("Поначалу ты переключал эту песню почти сразу. Потом дослушал до конца и добавил в избранное.")
            RecapSecondChance(skips: s.skips)
        default:
            detail("Дней, когда звучала эта песня, — \(s.visits). Интересно, какие из них ты помнишь?")
        }
    }

    func mosaicTracks(_ s: RecapStory) -> [ListeningTrack] {
        let featured = [s.first, s.typical, s.dayTrack, s.albumTrack, s.companion,
                        s.surprise, s.secondChance, recap?.artistTrack].compactMap { $0 }
        var pool = recap?.chart ?? []
        pool += s.radio ?? []
        pool += months.map(\.track)
        pool += featured
        var seen = Set<Int>()
        return pool.filter { seen.insert($0.id).inserted }
    }
}
