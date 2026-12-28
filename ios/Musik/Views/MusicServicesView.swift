import SwiftUI
import UniformTypeIdentifiers

struct MusicServiceTrack: Identifiable, Decodable {
    let id: String
    let artist, title: String
    let trackId: Int?
    let pending, failed: Bool
    let importedAt: String?

    var status: String {
        if let importedAt { return "Загружен · " + serviceDate(importedAt) }
        if trackId != nil { return "В библиотеке" }
        if pending { return "В очереди" }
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
    let canUpload, hasSource: Bool?
    let tracks, history: [MusicServiceTrack]
    var matched: Set<Int> { Set(tracks.compactMap(\.trackId)) }
    var missing: [MusicServiceTrack] { tracks.filter { $0.trackId == nil } }
}

@MainActor
struct MusicServicesView: View {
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
    @State private var filter = ServiceFilter.all

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
                CollectionHeader(title: "Сервисы") {
                    Button { Task { await run() } } label: {
                        Image(systemName: "arrow.clockwise").tapTarget()
                    }.accessibilityLabel("Обновить статус")
                }
                if busy { ProgressView("Обновляем данные…") }
                if let message {
                    Text(message).font(.subheadline).foregroundStyle(Theme.accentBright)
                }
                if let state {
                    if state.linked && !replacing && state.issue == nil {
                        library(state)
                    } else {
                        connection(state)
                    }
                } else if !busy {
                    Button { Task { await run() } } label: {
                        Label("Яндекс Музыка · повторить подключение", systemImage: "arrow.clockwise")
                    }.buttonStyle(.bordered)
                }
                if state?.linked != true || replacing || state?.issue != nil { vk }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 32)
            .disabled(busy)
        }
        .collectionScreen("Сервисы")
        .task { await run() }
        .refreshable { await run() }
        .onChange(of: phase) { _, value in
            if value == .active && input.isEmpty && !replacing && !chooseFiles && !confirmFiles { Task { await run() } }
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
        .foregroundStyle(Theme.muted).padding(16).collectionPanel()
    }

    @ViewBuilder private func connection(_ data: MusicServiceState) -> some View {
        CollectionHero(icon: "link", label: "Яндекс Музыка", title: data.linked ? "Обновить доступ" : "Подключить аккаунт",
                       detail: "Любимые треки, Моя волна и Премьера", motif: .wave)
        if let issue = data.issue { Text(issue).foregroundStyle(Theme.accentBright) }
        VStack(alignment: .leading, spacing: 12) {
            Text("Токен Яндекс Музыки").font(.headline)
            Text("Вставь свой токен доступа. Если аккаунт уже подключён через бота, обнови статус вверху.")
                .font(.subheadline).foregroundStyle(Theme.muted)
            HStack {
                SecureField("Токен доступа", text: $input)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .textFieldStyle(.roundedBorder)
                PasteButton(payloadType: String.self) { values in
                    input = values.first ?? ""
                }.labelStyle(.iconOnly).tint(Theme.accent)
            }
            Text("Musik проверит доступ к «Любимому» и сохранит токен на твоём сервере для ежедневных подборок. Привязка общая с ботом.")
                .font(.caption).foregroundStyle(Theme.muted)
            Button {
                Task { await run("connect") }
            } label: {
                Text(data.linked ? "Проверить и заменить" : "Проверить и подключить").frame(maxWidth: .infinity)
            }
            .buttonStyle(PrimaryButtonStyle())
            .disabled(input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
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
        CollectionHero(icon: "heart.fill", label: "Яндекс Музыка · " + (data.account ?? ""),
                       title: "Любимое", detail: "В Musik \(available) из \(data.tracks.count) · Загружено \(data.history.count)",
                       progress: data.tracks.isEmpty ? nil : Double(available) / Double(data.tracks.count))
        VStack(alignment: .leading, spacing: 12) {
            Toggle("Обновлять список ежедневно", isOn: Binding(get: { data.daily }, set: { enabled in
                Task { await run("daily", enabled: enabled) }
            })).tint(Theme.accent)
            Text("Список обновится на сервере. Импорт файлов и лайки запускаются вручную.")
                .font(.caption).foregroundStyle(Theme.muted)
            Divider()
            Button { Task { await run("sync") } } label: {
                Label("Сверить с Яндексом", systemImage: "arrow.triangle.2.circlepath")
            }
            if let updated = data.updated {
                Text("Последняя сверка · " + serviceDate(updated)).font(.caption).foregroundStyle(Theme.muted)
            }
            Menu {
                Button("Сменить аккаунт") { replacing = true; message = nil }
                Button("Отключить", role: .destructive) { disconnect = true }
            } label: { Label("Управление аккаунтом", systemImage: "person.crop.circle") }
        }.padding(16).collectionPanel()
        if missing.contains(where: { !$0.pending && $0.importedAt == nil && !$0.artist.isEmpty }) {
            if data.hasSource == true {
                Button { confirmImport = true } label: {
                    Label("Проверить папку сервера", systemImage: "folder").frame(maxWidth: .infinity)
                }.buttonStyle(PrimaryButtonStyle())
            }
            if data.hasSource != true && data.canUpload != true {
                Text("Импорт файлов выключен на сервере. Можно добавить в любимое уже найденные треки.")
                    .font(.caption).foregroundStyle(Theme.muted)
            }
            if data.canUpload == true {
                Button { chooseFiles = true } label: {
                    Label("Выбрать файлы на iPhone", systemImage: "square.and.arrow.up")
                        .frame(maxWidth: .infinity)
                }.buttonStyle(.bordered)
            }
        }
        if !data.matched.isEmpty {
            Button { confirmFavorites = true } label: {
                Label(newCount == 0 ? "Все доступные уже в любимом" : "Добавить в любимое · \(newCount)",
                      systemImage: "heart.fill").frame(maxWidth: .infinity)
            }.buttonStyle(.bordered).disabled(newCount == 0)
        }
        vk
        Picker("Треки", selection: $filter) {
            ForEach(ServiceFilter.allCases, id: \.self) { Text($0.rawValue).tag($0) }
        }.pickerStyle(.segmented)
        let rows = filter == .all ? data.tracks : (filter == .missing ? missing : data.history)
        if rows.isEmpty {
            Text(filter.empty).font(.subheadline).foregroundStyle(Theme.muted)
        }
        ForEach(rows) { track in
            HStack(spacing: 12) {
                if let id = track.trackId {
                    ArtworkView(trackId: id, size: 44, fallback: track.title, cornerRadius: 8)
                        .frame(width: 44, height: 44)
                } else {
                    Image(systemName: track.pending ? "clock" : "music.note")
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

    private func run(_ action: String? = nil, enabled: Bool? = nil) async {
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
                    body["token"] = input.trimmingCharacters(in: .whitespacesAndNewlines)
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
            } else if action == "import" {
                let pending = result.tracks.filter(\.pending).count
                message = pending > 0 ? "В очереди · \(pending). Обнови статус после обработки." : "Новых совпадений в папке нет."
            }
            if result.linked { await app.refreshFavorites() }
        } catch is CancellationError {
        } catch {
            guard !Task.isCancelled, session == app.sessionGeneration else { return }
            if action == nil || (error as? APIError)?.status == 409 { state = nil; replacing = false }
            message = error.localizedDescription
        }
    }
}

private enum ServiceFilter: String, CaseIterable {
    case all = "Все", missing = "Не найдены", history = "Загружено"
    var empty: String {
        switch self {
        case .all: "В Яндекс Музыке пока нет любимых треков."
        case .missing: "Все треки есть в Musik."
        case .history: "С этого аккаунта ещё ничего не загружали."
        }
    }
}
