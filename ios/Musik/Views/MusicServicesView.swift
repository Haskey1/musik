import SwiftUI
import UniformTypeIdentifiers

struct MusicServiceTrack: Identifiable, Decodable {
    let id: String
    let artist, title: String
    let trackId: Int?
    let pending, failed: Bool
    let importedAt: String?
    let source: String?
    let downloadState: String?
    let downloadError: String?
    let downloadAttempts: Int?

    var downloadActive: Bool {
        downloadState.map { ["queued", "downloading", "retry_wait", "downloaded"].contains($0) } ?? false
    }

    var canDownload: Bool {
        trackId == nil && !artist.isEmpty && !pending && (downloadState == nil || downloadState == "failed")
    }

    var status: String {
        if let importedAt { return "Загружен · " + serviceDate(importedAt) }
        if trackId != nil { return "В библиотеке" }
        if pending { return "В очереди на импорт" }
        let attempt = downloadAttempts.map { " · попытка \($0)" } ?? ""
        switch downloadState {
        case "queued": return "В очереди на скачивание"
        case "downloading": return "Скачиваем" + attempt
        case "retry_wait": return "Повторим позже" + attempt
        case "downloaded": return "Передан в Musik · ждём обновление каталога"
        case "in_library": return "В библиотеке"
        case "failed":
            switch downloadError {
            case "no_match": return "Не найдено · можно повторить"
            case "soulseek_search", "sc_search": return "Ошибка поиска · можно повторить"
            case "soulseek_transfer", "sc_transfer": return "Ошибка скачивания · можно повторить"
            default: return "Не удалось скачать · можно повторить"
            }
        default: break
        }
        if failed { return "Не удалось импортировать" }
        return artist.isEmpty ? "Нет исполнителя · проверь вручную" : "Нет в библиотеке"
    }
}

private func serviceDate(_ value: String) -> String {
    if let date = ISO8601DateFormatter().date(from: value) {
        return date.formatted(date: .abbreviated, time: .shortened)
    }
    return String(value.prefix(10))
}

struct MusicServiceState: Decodable {
    let linked, daily: Bool
    let revision: String
    let issue, account, updated: String?
    let added: Int?
    let queued: Int?
    let canUpload, hasSource: Bool?
    let morning: MorningPlan?
    let morningConfigured: Bool?
    let playlists: [String: String]?
    let timezone, morningDay: String?
    let lastQueued: Int?
    let sourceCounts: [String: Int]?
    let failedSources: [String]?
    let tracks, history: [MusicServiceTrack]
    var matched: Set<Int> { Set(tracks.compactMap(\.trackId)) }
    var missing: [MusicServiceTrack] { tracks.filter { $0.trackId == nil } }
}

@MainActor
struct MusicServicesView: View {
    enum Page: String {
        case services = "Сервисы", yandex = "Яндекс Музыка", likes = "Любимое"
        case history = "Загружено", account = "Аккаунт"
    }
    var page: Page = .services
    @EnvironmentObject private var app: AppState
    @Environment(\.scenePhase) private var phase
    @State private var state: MusicServiceState?
    @State private var input = ""
    @State private var busy = false
    @State private var message: String?
    @State private var replacing = false
    @State private var disconnect = false
    @State private var confirmFavorites = false
    @State private var confirmImport = false
    @State private var chooseFiles = false
    @State private var selectedFiles: [URL] = []
    @State private var confirmFiles = false
    @State private var yandexLogin = false
    @State private var filter = ServiceFilter.all

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
                if page == .services {
                    VStack(spacing: 0) {
                        destination(.yandex, "waveform", serviceStatus)
                        Divider()
                        vk
                    }.collectionPanel()
                } else if busy { ProgressView("Обновляем данные…") }
                if let message {
                    Text(message).font(.subheadline).foregroundStyle(Theme.accentBright)
                }
                if page != .services, let state {
                    if state.linked && !replacing && state.issue == nil {
                        switch page {
                        case .yandex: settings(state)
                        case .likes: library(state)
                        case .history: history(state)
                        case .account: account(state)
                        case .services: EmptyView()
                        }
                    } else {
                        connection(state)
                    }
                } else if page != .services && !busy {
                    Button { Task { await run() } } label: {
                        Label("Яндекс Музыка · повторить подключение", systemImage: "arrow.clockwise")
                    }.buttonStyle(.bordered)
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 32)
            .disabled(busy && page != .services)
        }
        .collectionScreen(page.rawValue)
        .task { await run() }
        .refreshable { await run() }
        .onChange(of: phase) { _, value in
            if value == .active && input.isEmpty && !replacing && !chooseFiles && !confirmFiles && !yandexLogin { Task { await run() } }
        }
        .onDisappear { input = "" }
        .onChange(of: app.sessionGeneration) { _, _ in
            state = nil
            input = ""
            message = nil
            replacing = false
            selectedFiles = []
            confirmFiles = false
            confirmFavorites = false
            confirmImport = false
            disconnect = false
            yandexLogin = false
        }
        .sheet(isPresented: $yandexLogin) {
            YandexLoginView { token in
                Task { await run("connect", token: token) }
            }
        }
        .fileImporter(isPresented: $chooseFiles, allowedContentTypes: [.audio], allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls):
                selectedFiles = urls
                confirmFiles = !urls.isEmpty
            case .failure:
                message = "Не удалось открыть выбранные файлы."
            }
        }
        .confirmationDialog("Передать файлы на сервер · \(selectedFiles.count)?", isPresented: $confirmFiles, titleVisibility: .visible) {
            Button("Передать") {
                let files = selectedFiles
                selectedFiles = []
                Task { await upload(files) }
            }
            Button("Отмена", role: .cancel) { selectedFiles = [] }
        } message: {
            Text("Будут отправлены все выбранные файлы. В общую библиотеку попадут совпадения с недостающими треками. До 64 МБ на файл.")
        }
        .confirmationDialog("Отключить Яндекс Музыку в Musik и боте?", isPresented: $disconnect, titleVisibility: .visible) {
            Button("Отключить", role: .destructive) { Task { await run("disconnect") } }
        } message: { Text("Загруженные треки и лайки останутся. Ежедневная синхронизация остановится до повторной привязки.") }
        .confirmationDialog("Добавить все доступные треки?", isPresented: $confirmFavorites, titleVisibility: .visible) {
            Button("Добавить в любимое") { Task { await run("favorites") } }
        } message: { Text("Сохраним только найденные в Musik треки. Существующие лайки останутся.") }
        .confirmationDialog("Импортировать недостающие треки?", isPresented: $confirmImport, titleVisibility: .visible) {
            Button("Начать импорт") { Task { await run("import") } }
        } message: { Text("Проверим подключённую папку с вашими записями. Найденные файлы попадут в общую библиотеку сервера.") }
    }

    private var vk: some View {
        HStack {
            Label("VK Музыка", systemImage: "music.note.list").font(.headline)
            Spacer()
            Text("Скоро").font(.caption.weight(.medium))
        }
        .foregroundStyle(Theme.muted).padding(16)
    }

    private var serviceStatus: String {
        guard let state else { return busy ? "Проверяем подключение…" : "Проверить подключение" }
        if state.issue != nil { return "Обновить доступ" }
        return state.linked ? "Подключено · " + (state.account ?? "") : "Подключить"
    }

    private func row(_ title: String, _ symbol: String, _ detail: String) -> some View {
        HStack(spacing: 14) {
            Image(systemName: symbol).foregroundStyle(Theme.accentBright).frame(width: 26)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.headline)
                Text(detail).font(.subheadline).foregroundStyle(Theme.muted)
            }
            Spacer()
            Image(systemName: "chevron.right").foregroundStyle(Theme.muted).font(.caption)
        }.padding(16).contentShape(Rectangle())
    }

    private func destination(_ target: Page, _ icon: String, _ detail: String) -> some View {
        NavigationLink { MusicServicesView(page: target) } label: {
            row(target.rawValue, icon, detail)
        }.buttonStyle(.plain)
    }

    @ViewBuilder private func settings(_ data: MusicServiceState) -> some View {
        VStack(spacing: 0) {
            destination(.likes, "heart.fill", "В Musik \(data.tracks.count - data.missing.count) из \(data.tracks.count)")
            Divider()
            destination(.history, "arrow.down.circle", "Треков · \(data.history.count)")
        }.collectionPanel()
        Text("Настройки").font(.subheadline).foregroundStyle(Theme.muted).padding(.leading, 14)
        VStack(spacing: 0) {
            if let plan = data.morning {
                NavigationLink { MorningSettingsView(data: data, plan: plan) } label: {
                    row("Утренние загрузки", "sunrise.fill",
                        data.morningConfigured == false ? "По правилам Discovery" : plan.summary)
                }.buttonStyle(.plain)
                Divider()
            }
            destination(.account, "person.crop.circle", serviceStatus)
        }.collectionPanel()
    }

    private func account(_ data: MusicServiceState) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            Label(serviceStatus, systemImage: "person.crop.circle")
            Divider()
            Button("Сменить аккаунт") { replacing = true; message = nil }
            Button("Отключить", role: .destructive) { disconnect = true }
        }.frame(maxWidth: .infinity, alignment: .leading).padding(16).collectionPanel()
    }

    @ViewBuilder private func history(_ data: MusicServiceState) -> some View {
        let days = Dictionary(grouping: data.history) { String(($0.importedAt ?? "").prefix(10)) }
        if days.isEmpty { Text("С этого аккаунта ещё ничего не загружали.").foregroundStyle(Theme.muted) }
        ForEach(days.keys.sorted(by: >), id: \.self) { date in
            let sources = Dictionary(grouping: days[date] ?? []) { $0.source ?? "Любимое" }
            Text(date.split(separator: "-").reversed().joined(separator: ".")).font(.headline)
            ForEach(sources.keys.sorted(), id: \.self) { source in
                Text(source).font(.subheadline.bold()).foregroundStyle(Theme.accentBright)
                trackRows(sources[source] ?? [])
            }
        }
    }

    @ViewBuilder private func connection(_ data: MusicServiceState) -> some View {
        CollectionHero(icon: "link", label: "Яндекс Музыка", title: data.linked ? "Обновить доступ" : "Подключить аккаунт",
                       detail: "Любимые треки, Моя волна и Премьера", motif: .wave)
        if let issue = data.issue { Text(issue).foregroundStyle(Theme.accentBright) }
        VStack(alignment: .leading, spacing: 12) {
            Text("Войти через Яндекс ID").font(.headline)
            Text("Пароль вводится только на сайте Яндекса. Musik получит токен доступа и сохранит его на твоём сервере для «Любимого» и ежедневных подборок. Привязка общая с ботом.")
                .font(.subheadline).foregroundStyle(Theme.muted)
            Button {
                guard URL(string: app.api.settings.baseURL)?.scheme?.lowercased() == "https" else {
                    message = "Для входа через Яндекс ID подключись к Musik по HTTPS."
                    return
                }
                yandexLogin = true
            } label: {
                Text("Войти через Яндекс ID").frame(maxWidth: .infinity)
            }
            .buttonStyle(PrimaryButtonStyle())
            DisclosureGroup("Ввести токен вручную") {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Если встроенный вход недоступен, вставь готовый токен доступа.")
                        .font(.caption).foregroundStyle(Theme.muted)
                    HStack {
                        SecureField("Токен доступа", text: $input)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                            .textFieldStyle(.roundedBorder)
                        PasteButton(payloadType: String.self) { values in
                            input = values.first ?? ""
                        }.labelStyle(.iconOnly).tint(Theme.accent)
                    }
                    Button {
                        Task { await run("connect") }
                    } label: {
                        Text(data.linked ? "Проверить и заменить" : "Проверить и подключить").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .disabled(input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                .padding(.top, 8)
            }
            .font(.subheadline.weight(.medium))
            if replacing {
                Button("Отмена") { input = ""; replacing = false }
            } else if data.linked {
                Button("Отключить", role: .destructive) { disconnect = true }
            }
        }.padding(16).collectionPanel()
    }

    @ViewBuilder private func library(_ data: MusicServiceState) -> some View {
        let missing = data.missing
        let available = data.tracks.count - missing.count
        let newCount = data.matched.subtracting(app.favoriteTracks).count
        let downloadable = missing.filter(\.canDownload)
        let active = missing.filter(\.downloadActive)
        CollectionHero(icon: "heart.fill", label: "Яндекс Музыка · " + (data.account ?? ""),
                       title: "Любимое", detail: "В Musik \(available) из \(data.tracks.count) · Загружено \(data.history.count)",
                       progress: data.tracks.isEmpty ? nil : Double(available) / Double(data.tracks.count))
        if !downloadable.isEmpty {
            Button { Task { await run("download") } } label: {
                Label("Скачать отсутствующие · \(downloadable.count)", systemImage: "arrow.down.circle.fill")
                    .frame(maxWidth: .infinity)
            }.buttonStyle(PrimaryButtonStyle())
            Text("Загрузка выполняется на сервере. Яндекс передаёт только список и метаданные треков.")
                .font(.caption).foregroundStyle(Theme.muted)
        }
        if !active.isEmpty {
            Button { Task { await run() } } label: {
                Label("Обновить статусы скачивания · \(active.count)", systemImage: "arrow.clockwise")
            }
        }
        VStack(alignment: .leading, spacing: 12) {
            Toggle("Обновлять список ежедневно", isOn: Binding(get: { data.daily }, set: { enabled in
                Task { await run("daily", enabled: enabled) }
            })).tint(Theme.accent)
            Text("Список, скачивание и добавление в «Любимое» Musik запускаются отдельно.")
                .font(.caption).foregroundStyle(Theme.muted)
            Divider()
            Button { Task { await run("sync") } } label: {
                Label("Обновить список лайков", systemImage: "arrow.clockwise")
            }
            if let updated = data.updated {
                Text("Последняя сверка · " + serviceDate(updated)).font(.caption).foregroundStyle(Theme.muted)
            }
        }.padding(16).collectionPanel()
        if data.hasSource == true || data.canUpload == true {
            DisclosureGroup("Импорт собственных аудиофайлов") {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Если записи уже есть у тебя, можно передать их напрямую вместо скачивания.")
                        .font(.caption).foregroundStyle(Theme.muted)
                    if data.hasSource == true {
                        Button { confirmImport = true } label: {
                            Label("Проверить папку на сервере", systemImage: "square.and.arrow.down")
                                .frame(maxWidth: .infinity)
                        }.buttonStyle(.bordered)
                    }
                    if data.canUpload == true {
                        Button { chooseFiles = true } label: {
                            Label("Выбрать файлы на iPhone", systemImage: "square.and.arrow.up")
                                .frame(maxWidth: .infinity)
                        }.buttonStyle(.bordered)
                    }
                }.padding(.top, 8)
            }
            .font(.subheadline.weight(.medium))
            .padding(16).collectionPanel()
        }
        if !data.matched.isEmpty {
            Button { confirmFavorites = true } label: {
                Label(newCount == 0 ? "Все доступные уже в любимом" : "В «Любимое» Musik · \(newCount)",
                      systemImage: "heart.fill").frame(maxWidth: .infinity)
            }.buttonStyle(.bordered).disabled(newCount == 0)
        }
        Picker("Треки", selection: $filter) {
            ForEach(ServiceFilter.allCases, id: \.self) { Text($0.rawValue).tag($0) }
        }.pickerStyle(.segmented)
        let rows = filter == .all ? data.tracks : missing
        if rows.isEmpty {
            Text(filter.empty).font(.subheadline).foregroundStyle(Theme.muted)
        }
        trackRows(rows)
    }

    private func trackRows(_ rows: [MusicServiceTrack]) -> some View {
        ForEach(rows) { track in
            HStack(spacing: 12) {
                if let id = track.trackId {
                    ArtworkView(trackId: id, size: 44, fallback: track.title, cornerRadius: 8)
                        .frame(width: 44, height: 44)
                } else {
                    Image(systemName: track.downloadActive || track.pending ? "clock" : "music.note")
                        .foregroundStyle(Theme.accentBright).frame(width: 44, height: 44).collectionPanel()
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(track.title).font(.subheadline.weight(.semibold))
                    if !track.artist.isEmpty { Text(track.artist).font(.caption).foregroundStyle(Theme.muted) }
                    Text(track.status).font(.caption).foregroundStyle(Theme.accentBright)
                }
                Spacer(minLength: 0)
            }
        }
    }

    private func upload(_ files: [URL]) async {
        guard !busy, let revision = state?.revision else { return }
        let session = app.sessionGeneration
        busy = true
        var queued = 0
        var issue: String?
        for (index, file) in files.enumerated() {
            guard session == app.sessionGeneration, !Task.isCancelled else { busy = false; return }
            message = "Передаём файл \(index + 1) из \(files.count)"
            do {
                try await app.api.uploadServiceFile(file, revision: revision)
                queued += 1
            } catch {
                issue = error.localizedDescription
                if (error as? APIError)?.status != 422 { break }
            }
        }
        busy = false
        guard session == app.sessionGeneration else { return }
        await run()
        if message == nil {
            message = "В очередь добавлено \(queued) из \(files.count)." + (issue.map { " " + $0 } ?? "")
        }
    }

    private func run(_ action: String? = nil, enabled: Bool? = nil, token: String? = nil) async {
        guard !busy else { return }
        busy = true
        message = nil
        defer { busy = false }
        let api = app.api
        let session = app.sessionGeneration
        let path = "/api/services/yandex"
        do {
            let result: MusicServiceState
            if let action, let previous = state {
                var body: [String: Any] = ["action": action, "revision": previous.revision]
                if let enabled { body["enabled"] = enabled }
                if action == "connect" {
                    body["token"] = token ?? input.trimmingCharacters(in: .whitespacesAndNewlines)
                    input = ""
                }
                result = try await api.post(path, body, timeout: 95)
            } else {
                result = try await api.get(path, timeout: 95)
            }
            guard !Task.isCancelled, session == app.sessionGeneration else { return }
            if state?.revision != result.revision { filter = .all }
            state = result
            replacing = false
            if let added = result.added {
                message = "Добавлено в любимое · \(added)"
                app.homeRevision += 1
            } else if action == "connect" {
                message = "Яндекс Музыка подключена" + (result.account.map { " · " + $0 } ?? "")
            } else if action == "sync" {
                message = "В списке \(result.tracks.count) · В Musik \(result.matched.count) · Не найдено \(result.missing.count)"
            } else if action == "import" {
                let pending = result.tracks.filter(\.pending).count
                message = pending > 0 ? "В очереди · \(pending). Обнови статус после обработки." : "Новых совпадений в папке нет."
            } else if action == "download" {
                let queued = result.queued ?? 0
                message = queued > 0 ? "Добавлено в очередь скачивания · \(queued)" : "Новых заданий нет. Статусы обновлены."
            }
            if result.linked && page == .likes { await app.refreshFavorites() }
        } catch is CancellationError {
        } catch {
            guard !Task.isCancelled, session == app.sessionGeneration else { return }
            if action == nil || (error as? APIError)?.status == 409 { state = nil; replacing = false }
            message = error.localizedDescription
        }
    }
}

private enum ServiceFilter: String, CaseIterable {
    case all = "Все", missing = "Не найдены"
    var empty: String {
        switch self {
        case .all: "В Яндекс Музыке пока нет любимых треков."
        case .missing: "Все треки есть в Musik."
        }
    }
}
