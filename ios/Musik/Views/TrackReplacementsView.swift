import AVFoundation
import SwiftUI

struct ReplacementCandidate: Decodable, Identifiable {
    let id: Int
    let title: String
    let source: String
    let format: String
    let duration: Double
}

struct TrackReplacement: Decodable, Identifiable {
    let trackId: Int
    let artist: String
    let title: String
    let duration: Double
    let status: String
    let revision: String
    let candidates: [ReplacementCandidate]
    let selected: Int?

    var id: Int { trackId }

    var isWorking: Bool { ["queued", "searching", "applying"].contains(status) }

    var statusText: String {
        switch status {
        case "queued": return "Поиск в очереди"
        case "searching": return "Ищем и скачиваем версии…"
        case "review": return "На проверке · \(candidates.count) \(candidates.count == 1 ? "версия" : "версии")"
        case "not_found": return "Подходящих версий пока нет"
        case "search_failed": return "Не удалось загрузить версии"
        case "rejected": return "Версии отклонены"
        case "applying": return "Заменяем версию…"
        case "apply_failed": return "Не удалось завершить замену"
        case "replaced": return "Версия заменена"
        default: return "Состояние недоступно"
        }
    }
}

private struct TrackReplacementsResponse: Decodable {
    let tracks: [TrackReplacement]
}

extension APIClient {
    func trackReplacements() async throws -> [TrackReplacement] {
        try await get("/api/track-replacements", as: TrackReplacementsResponse.self).tracks
    }

    func trackReplacement(_ id: Int) async throws -> TrackReplacement {
        try await get("/api/track-replacements/\(id)")
    }

    func changeTrackReplacement(_ track: TrackReplacement, action: String, candidate: Int? = nil) async throws {
        var body: [String: Any] = ["action": action, "revision": track.revision]
        if let candidate { body["candidate_id"] = candidate }
        _ = try await send("POST", "/api/track-replacements/\(track.id)", body: body)
    }
}

@MainActor
struct TrackReplacementsView: View {
    @EnvironmentObject private var app: AppState
    @State private var tracks: [TrackReplacement]?
    @State private var error: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                if let tracks {
                    if tracks.isEmpty {
                        EmptyHint(text: "Отметь трек с цензурой в плеере, чтобы найти другие версии.")
                    }
                    ForEach(tracks) { track in
                        NavigationLink(value: Route.replacement(track.id)) {
                            HStack(spacing: 12) {
                                ArtworkView(trackId: track.id, size: 44, fallback: track.title, cornerRadius: 8)
                                    .frame(width: 44, height: 44)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(track.title).font(.subheadline.weight(.semibold))
                                    Text(track.artist).font(.caption).foregroundStyle(Theme.muted)
                                    Text(track.statusText)
                                        .font(.caption)
                                        .foregroundStyle(track.status == "review" ? Theme.accentBright : Theme.muted)
                                }
                                Spacer(minLength: 0)
                                Image(systemName: "chevron.right")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(Theme.muted)
                            }
                            .warmCard(radius: 16, padding: 11)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                } else if error == nil {
                    ProgressView().frame(maxWidth: .infinity)
                }
                if let error {
                    Text(error).font(.footnote).foregroundStyle(Theme.muted)
                    Button("Обновить") { Task { await load() } }.buttonStyle(ChipButtonStyle())
                }
            }
            .padding(16)
        }
        .background(Theme.backdrop)
        .navigationTitle("Замены треков")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await load() }
        .task {
            while !Task.isCancelled {
                await load()
                if error != nil { break }
                try? await Task.sleep(nanoseconds: 5_000_000_000)
            }
        }
    }

    private func load() async {
        do {
            let latest = try await app.api.trackReplacements()
            for track in latest where track.status == "replaced" {
                app.offline.refreshReplacedTrack(track.id, duration: track.duration, revision: track.revision)
            }
            tracks = latest
            error = nil
        } catch is CancellationError {
        } catch {
            self.error = error.localizedDescription
        }
    }
}

@MainActor
struct TrackReplacementReview: View {
    let trackID: Int
    @EnvironmentObject private var app: AppState
    @EnvironmentObject private var player: PlayerController
    @StateObject private var preview = ReplacementPreviewPlayer()
    @State private var track: TrackReplacement?
    @State private var candidate: ReplacementCandidate?
    @State private var compareCandidate = true
    @State private var confirming = false
    @State private var isChanging = false
    @State private var error: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let track {
                    header(track)
                    if track.status == "review", let candidate {
                        comparison(track, candidate: candidate)
                        candidates(track)
                        Button("Заменить выбранной версией") {
                            preview.pause()
                            confirming = true
                        }
                        .buttonStyle(PrimaryButtonStyle())
                        .frame(maxWidth: .infinity)
                        Button("Ни одна не подходит") { change(track, action: "reject") }
                            .frame(maxWidth: .infinity, minHeight: 44)
                    } else {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(track.statusText).font(.headline)
                            if track.isWorking { ProgressView() }
                            if ["not_found", "search_failed", "rejected", "apply_failed"].contains(track.status) {
                                Button("Искать снова") { change(track, action: "retry_search") }
                                    .buttonStyle(ChipButtonStyle())
                            }
                            if track.status == "apply_failed", let selected = track.selected {
                                Button("Повторить замену") { change(track, action: "retry_apply", candidateID: selected) }
                                    .buttonStyle(ChipButtonStyle())
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .warmCard(radius: 17)
                    }
                } else if error == nil {
                    ProgressView().frame(maxWidth: .infinity)
                }
                if let message = error ?? preview.error {
                    Text(message).font(.footnote).foregroundStyle(Theme.muted)
                }
            }
            .disabled(isChanging)
            .padding(16)
        }
        .background(Theme.backdrop)
        .navigationTitle("Проверка версии")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .confirmationDialog("Заменить трек?", isPresented: $confirming, titleVisibility: .visible) {
            if let track, let candidate {
                Button("Заменить") { change(track, action: "approve", candidateID: candidate.id) }
            }
            Button("Отмена", role: .cancel) {}
        } message: {
            Text("Выбранная версия станет основной в общей медиатеке.")
        }
        .refreshable { await load() }
        .task {
            while !Task.isCancelled {
                await load()
                if error != nil { break }
                try? await Task.sleep(nanoseconds: 4_000_000_000)
            }
        }
        .onDisappear { preview.stop() }
    }

    private func header(_ track: TrackReplacement) -> some View {
        HStack(spacing: 12) {
            ArtworkView(trackId: track.id, size: 60, fallback: track.title, cornerRadius: 11)
                .frame(width: 60, height: 60)
            VStack(alignment: .leading, spacing: 4) {
                Text(track.title).font(.headline)
                Text(track.artist).font(.subheadline).foregroundStyle(Theme.muted)
                if track.status != "replaced" {
                    Text("Текущая версия · с цензурой").font(.caption).foregroundStyle(Theme.muted)
                }
            }
        }
    }

    private func comparison(_ track: TrackReplacement, candidate: ReplacementCandidate) -> some View {
        VStack(spacing: 10) {
            Picker("Версия для прослушивания", selection: $compareCandidate) {
                Text("A · Текущая").tag(false)
                Text("B · Кандидат").tag(true)
            }
            .pickerStyle(.segmented)
            .onChange(of: compareCandidate) { _ in
                prepare(track, candidate: candidate)
            }

            HStack(spacing: 11) {
                Button {
                    if preview.playing {
                        preview.pause()
                    } else {
                        player.pause()
                        if !preview.hasItem { prepare(track, candidate: candidate) }
                        preview.play()
                    }
                } label: {
                    Image(systemName: preview.playing ? "pause.fill" : "play.fill")
                        .frame(width: 44, height: 44)
                        .background(Theme.accentBright, in: Circle())
                        .foregroundStyle(Theme.background)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(preview.playing ? "Пауза" : "Воспроизвести")

                VStack(alignment: .leading, spacing: 4) {
                    Text(compareCandidate ? candidate.title : "Текущая версия")
                        .font(.caption)
                        .lineLimit(1)
                    let duration = max(1, compareCandidate ? candidate.duration : track.duration)
                    Slider(value: Binding(get: { min(preview.position, duration) }, set: { preview.seek(to: $0) }),
                           in: 0...duration)
                        .accessibilityLabel("Позиция в треке")
                    HStack {
                        Text(replacementTime(preview.position))
                        Spacer()
                        Text(replacementTime(duration))
                    }
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(Theme.muted)
                }
            }
        }
        .warmCard(radius: 17, padding: 11)
    }

    private func candidates(_ track: TrackReplacement) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Найденные версии").font(.subheadline.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            ForEach(track.candidates) { option in
                let selected = option.id == candidate?.id
                Button {
                    candidate = option
                    if compareCandidate {
                        prepare(track, candidate: option)
                    } else {
                        compareCandidate = true
                    }
                } label: {
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(option.title).font(.subheadline.weight(.semibold))
                            Text("\(option.format) · \(replacementTime(option.duration)) · \(option.source)")
                                .font(.caption).foregroundStyle(Theme.muted)
                        }
                        Spacer(minLength: 4)
                        Image(systemName: selected ? "largecircle.fill.circle" : "circle")
                            .foregroundStyle(selected ? Theme.accentBright : Theme.muted)
                            .accessibilityHidden(true)
                    }
                    .padding(11)
                    .frame(minHeight: 44)
                    .background(selected ? Theme.panel : Theme.surface, in: RoundedRectangle(cornerRadius: 13))
                    .overlay {
                        RoundedRectangle(cornerRadius: 13)
                            .strokeBorder(selected ? Theme.accent.opacity(0.7) : Theme.muted.opacity(0.2))
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
    }

    private func prepare(_ track: TrackReplacement, candidate: ReplacementCandidate) {
        do {
            let url: URL
            let duration: Double
            if compareCandidate {
                url = try app.api.url("/api/track-replacements/\(track.id)/preview/\(track.revision)/\(candidate.id)")
                duration = candidate.duration
            } else {
                url = try app.api.url("/api/stream/\(track.id)", query: [.init(name: "q", value: "aac")])
                duration = track.duration
            }
            var options: [String: Any] = [:]
            let headers = app.api.authHeaders()
            if !headers.isEmpty { options["AVURLAssetHTTPHeaderFieldsKey"] = headers }
            let cookies = app.api.cookies(for: url)
            if !cookies.isEmpty { options[AVURLAssetHTTPCookiesKey] = cookies }
            preview.replace(with: AVPlayerItem(asset: AVURLAsset(url: url, options: options)), duration: duration)
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func load() async {
        do {
            let next = try await app.api.trackReplacement(trackID)
            if next.revision != track?.revision || next.status != track?.status {
                preview.stop()
                candidate = next.candidates.first
                compareCandidate = true
            }
            if next.status == "replaced" {
                app.offline.refreshReplacedTrack(next.id, duration: next.duration, revision: next.revision)
            }
            track = next
            error = nil
        } catch is CancellationError {
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func change(_ track: TrackReplacement, action: String, candidateID: Int? = nil) {
        isChanging = true
        preview.stop()
        Task {
            defer { isChanging = false }
            do {
                try await app.api.changeTrackReplacement(track, action: action, candidate: candidateID)
                await load()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}

@MainActor
private final class ReplacementPreviewPlayer: ObservableObject {
    @Published private(set) var position = 0.0
    @Published private(set) var playing = false
    @Published private(set) var error: String?
    private let player = AVPlayer()
    private var timer: Task<Void, Never>?
    private var seekTask: Task<Void, Never>?
    private var duration = 0.0
    private var isSeeking = false

    var hasItem: Bool { player.currentItem != nil }

    func replace(with item: AVPlayerItem, duration: Double) {
        self.duration = max(1, duration)
        player.pause()
        player.replaceCurrentItem(with: item)
        error = nil
        seek(to: min(position, self.duration))
    }

    func play() {
        guard hasItem else { return }
        playing = true
        if position >= duration - 0.15 {
            seek(to: 0)
        } else if !isSeeking {
            player.play()
        }
        timer?.cancel()
        timer = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 200_000_000)
                guard !Task.isCancelled, let self else { break }
                self.tick()
            }
        }
    }

    func pause() {
        playing = false
        player.pause()
        timer?.cancel()
    }

    func stop() {
        pause()
        seekTask?.cancel()
        player.replaceCurrentItem(with: nil)
        position = 0
        isSeeking = false
        error = nil
    }

    func seek(to seconds: Double) {
        position = seconds
        guard hasItem else { return }
        seekTask?.cancel()
        isSeeking = true
        let time = CMTime(seconds: seconds, preferredTimescale: 600)
        seekTask = Task { [weak self] in
            guard let self else { return }
            _ = await self.player.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero)
            guard !Task.isCancelled else { return }
            self.isSeeking = false
            if self.playing { self.player.play() }
        }
    }

    private func tick() {
        if player.currentItem?.status == .failed {
            error = "Не удалось загрузить аудио. Выбери версию ещё раз."
            pause()
            player.replaceCurrentItem(with: nil)
            return
        }
        if !isSeeking {
            let time = player.currentTime().seconds
            if time.isFinite {
                position = max(0, time)
                if position >= duration - 0.15 { pause() }
            }
        }
    }
}

private func replacementTime(_ seconds: Double) -> String {
    let time = Int(max(0, seconds))
    return String(format: "%d:%02d", time / 60, time % 60)
}
