import AVFoundation
import SwiftUI

struct ReplacementCandidate: Decodable, Identifiable {
    let id: Int
    let title: String
    let source: String
    let channel: String?
    let videoId: String?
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
                    let review = tracks.filter { $0.status == "review" }.count
                    CollectionHero(icon: "arrow.triangle.2.circlepath", label: "Библиотека",
                                   title: review == 0 ? "Замены треков" : "На проверке · \(review)",
                                   detail: "Поиск и выбор версий", motif: .versions)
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
                            .padding(11).collectionPanel()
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
        .collectionScreen("Замены треков")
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

private struct ReplacementHit: Decodable, Identifiable {
    let videoId: String
    let title: String
    let channel: String
    let duration: Double
    var id: String { videoId }
}

private struct ReplacementResults: Decodable {
    let results: [ReplacementHit]
}

@MainActor
struct TrackReplacementReview: View {
    let trackID: Int
    @EnvironmentObject private var app: AppState
    @EnvironmentObject private var player: PlayerController
    @StateObject private var preview = ReplacementPreviewPlayer()
    @State private var track: TrackReplacement?
    @State private var candidate: ReplacementCandidate?
    @State private var loadGeneration = 0
    @State private var showSearch = false
    @State private var query = ""
    @State private var results: [ReplacementHit]?
    @State private var confirming = false
    @State private var isChanging = false
    @State private var error: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let track {
                    header(track).padding(12).collectionPanel()
                    if !track.isWorking && track.status != "replaced" {
                        versions(track)
                    }
                    if track.status == "review" {
                        manualButton(track)
                        if candidate != nil {
                            Button("Заменить выбранной версией") {
                                preview.pause()
                                confirming = true
                            }
                            .buttonStyle(PrimaryButtonStyle())
                            .frame(maxWidth: .infinity)
                        }
                        Button("Ни одна не подходит") { change(track, action: "reject") }
                            .frame(maxWidth: .infinity, minHeight: 44)
                    } else {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(track.statusText).font(.headline)
                            if track.isWorking { ProgressView() }
                            if ["not_found", "search_failed", "rejected", "apply_failed"].contains(track.status) {
                                manualButton(track)
                                Button("Повторить автопоиск") { change(track, action: "retry_search") }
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
        .collectionScreen("Проверка версии")
        .toolbar(.visible, for: .navigationBar)
        .sheet(isPresented: $showSearch) {
            if let track {
                ReplacementSearch(track: track, query: $query, results: $results) { videoId in
                    showSearch = false
                    Task { await load(selecting: videoId) }
                }
            }
        }
        .confirmationDialog("Заменить трек?", isPresented: $confirming, titleVisibility: .visible) {
            if let track, let candidate {
                Button("Заменить") { change(track, action: "approve", candidateID: candidate.id) }
            }
            Button("Отмена", role: .cancel) {}
        } message: {
            if let candidate {
                Text("«\(candidate.title)» станет основной версией в общей медиатеке. Лайки и история сохранятся.")
            }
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

    private func manualButton(_ track: TrackReplacement) -> some View {
        Button {
            preview.pause()
            if query.isEmpty { query = "\(track.artist) \(track.title)" }
            showSearch = true
        } label: {
            Label("Найти вручную", systemImage: "magnifyingglass")
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(Theme.surface, in: RoundedRectangle(cornerRadius: 13))
        }
    }

    private func header(_ track: TrackReplacement) -> some View {
        HStack(spacing: 12) {
            ArtworkView(trackId: track.id, size: 60, fallback: track.title, cornerRadius: 11)
                .frame(width: 60, height: 60)
            VStack(alignment: .leading, spacing: 4) {
                Text(track.title).font(.headline)
                Text(track.artist).font(.subheadline).foregroundStyle(Theme.muted)
                if track.status != "replaced" {
                    Text("Отмечено как трек с цензурой").font(.caption).foregroundStyle(Theme.muted)
                }
            }
        }
    }

    private func versions(_ track: TrackReplacement) -> some View {
        let duration = max(1, candidate?.duration ?? track.duration)
        return VStack(spacing: 8) {
            versionRow(track, option: nil)
            if track.status == "review" {
                ForEach(track.candidates) { option in
                    versionRow(track, option: option)
                }
            }
            HStack(spacing: 10) {
                Text(replacementTime(preview.position))
                Slider(value: Binding(
                    get: { min(preview.position, duration) },
                    set: { preview.seek(to: $0) }
                ), in: 0...duration)
                .accessibilityLabel("Позиция в выбранной версии")
                Text(replacementTime(duration))
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(Theme.muted)
            .padding(.horizontal, 4)
        }
    }

    private func versionRow(_ track: TrackReplacement, option: ReplacementCandidate?) -> some View {
        let selected = option?.id == candidate?.id
        let playing = selected && preview.playing
        return Button {
            listen(track, option: option)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: playing ? "pause.fill" : "play.fill")
                    .font(.subheadline)
                    .frame(width: 38, height: 38)
                    .foregroundStyle(selected ? Theme.background : Theme.accentBright)
                    .background(selected ? Theme.accentBright : Theme.accent.opacity(0.12), in: Circle())
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(option?.title ?? "Текущая версия")
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(2)
                    if let option {
                        Text([option.channel, option.source, option.format]
                            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                            .lineLimit(2)
                            .font(.caption).foregroundStyle(Theme.muted)
                    } else {
                        Text("В медиатеке").font(.caption).foregroundStyle(Theme.muted)
                    }
                }
                Spacer(minLength: 0)
                Text(replacementTime(option?.duration ?? track.duration))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(selected ? Theme.accentBright : Theme.muted)
            }
            .padding(11)
            .background(selected ? Theme.panel : Theme.surface, in: RoundedRectangle(cornerRadius: 13))
            .overlay {
                RoundedRectangle(cornerRadius: 13)
                    .strokeBorder(selected ? Theme.accent.opacity(0.7) : Theme.muted.opacity(0.2))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityHint(playing ? "Поставить на паузу" : "Слушать с выбранной позиции")
    }

    private func listen(_ track: TrackReplacement, option: ReplacementCandidate?) {
        let same = candidate?.id == option?.id
        if same && preview.playing {
            preview.pause()
            return
        }
        player.pause()
        if same && preview.hasItem {
            preview.play()
            return
        }
        preview.pause()
        do {
            let url: URL
            let duration: Double
            if let candidate = option {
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
            candidate = option
            error = nil
            preview.play()
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func load(selecting videoId: String? = nil) async {
        loadGeneration += 1
        let generation = loadGeneration
        do {
            let next = try await app.api.trackReplacement(trackID)
            guard generation == loadGeneration else { return }
            if next.revision != track?.revision || next.status != track?.status {
                confirming = false
                let position = preview.position
                preview.stop()
                candidate = nil
                if next.status == "review" {
                    preview.seek(to: min(position, next.duration))
                }
            }
            if let videoId, next.status == "review",
               let added = next.candidates.first(where: { $0.videoId == videoId }) {
                let position = preview.position
                preview.stop()
                candidate = added
                preview.seek(to: min(position, added.duration))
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
private struct ReplacementSearch: View {
    let track: TrackReplacement
    @Binding var query: String
    @Binding var results: [ReplacementHit]?
    let onAdded: (String) -> Void
    @EnvironmentObject private var app: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var loading = false
    @State private var downloading: String?
    @State private var message: String?

    private var busy: Bool { loading || downloading != nil }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    TextField("Исполнитель или название", text: $query)
                        .submitLabel(.search)
                        .onSubmit { search() }
                        .onChange(of: query) { _ in
                            results = nil
                            message = nil
                        }
                    Button("Найти") { search() }
                        .disabled(query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                .warmCard(radius: 14, padding: 12)
                .disabled(busy)

                if let message {
                    Text(message).font(.footnote).foregroundStyle(Theme.accentBright)
                }
                if loading {
                    ProgressView("Ищем на YouTube…").frame(maxWidth: .infinity)
                } else if let results {
                    if results.isEmpty {
                        EmptyHint(text: "Нет совпадений по длительности. Попробуй изменить запрос.")
                    } else {
                        Text(downloading == nil ? "Выбери запись для сравнения с текущей" : "Скачиваем и проверяем звук…")
                            .font(.footnote).foregroundStyle(Theme.muted)
                        ScrollView {
                            LazyVStack(spacing: 9) {
                                ForEach(results) { hit in
                                    resultRow(hit)
                                }
                            }
                        }
                    }
                } else {
                    Text("Ищем на YouTube в пределах 30 секунд от длины трека. Попробуй добавить «без цензуры» или «explicit».")
                        .font(.footnote).foregroundStyle(Theme.muted)
                }
                Spacer(minLength: 0)
            }
            .padding(16)
            .collectionScreen("Ручной поиск")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Закрыть") { dismiss() }.disabled(busy)
                }
            }
        }
        .interactiveDismissDisabled(busy)
    }

    private func resultRow(_ hit: ReplacementHit) -> some View {
        let added = track.status == "review" && track.candidates.contains { $0.videoId == hit.id }
        return Button {
            add(hit)
        } label: {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(hit.title).font(.subheadline.weight(.semibold))
                    Text(hit.channel).font(.caption).foregroundStyle(Theme.muted)
                    Text("\(replacementTime(hit.duration)) · \(added ? "Уже в списке" : "Добавить для сравнения")")
                        .font(.caption).foregroundStyle(Theme.accentBright)
                }
                Spacer(minLength: 4)
                if downloading == hit.id {
                    ProgressView()
                } else {
                    Image(systemName: added ? "checkmark.circle" : "arrow.down.circle")
                        .foregroundStyle(Theme.accentBright)
                }
            }
            .warmCard(radius: 14, padding: 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(busy || added)
    }

    private func search() {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !busy else { return }
        loading = true
        message = nil
        Task {
            defer { loading = false }
            do {
                let response: ReplacementResults = try await app.api.post(
                    "/api/track-replacements/\(track.id)",
                    ["action": "search", "revision": track.revision, "query": text], timeout: 35)
                results = response.results
            } catch {
                message = error.localizedDescription
            }
        }
    }

    private func add(_ hit: ReplacementHit) {
        guard !busy else { return }
        downloading = hit.id
        message = nil
        Task {
            defer { downloading = nil }
            do {
                _ = try await app.api.send("POST", "/api/track-replacements/\(track.id)",
                    body: ["action": "add_candidate", "revision": track.revision, "video_id": hit.id],
                    timeout: 190)
                onAdded(hit.id)
            } catch {
                message = error.localizedDescription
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
