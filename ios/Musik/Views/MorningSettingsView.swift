import SwiftUI

struct MorningPlan: Decodable, Equatable {
    var enabled: Bool
    let time: String
    let version: String?
    var days: [Int]
    var limits: [String: Int]

    static let weekdays = ["Пн", "Вт", "Ср", "Чт", "Пт", "Сб", "Вс"]
    var dayLabel: String {
        if days.count == 7 { return "Каждый день" }
        if days == Array(1...5) { return "По будням" }
        return days.compactMap { (1...7).contains($0) ? Self.weekdays[$0 - 1] : nil }.joined(separator: ", ")
    }
    var summary: String { enabled ? "\(dayLabel) · \(time)" : "Выключено" }
    var total: Int { limits.values.reduce(0, +) }
    var payload: [String: Any] {
        var values: [String: Any] = ["enabled": enabled, "time": time, "days": days, "limits": limits]
        if let version { values["version"] = version }
        return values
    }
}

@MainActor
struct MorningSettingsView: View {
    @EnvironmentObject private var app: AppState
    @Environment(\.dismiss) private var dismiss
    let data: MusicServiceState
    @State private var plan: MorningPlan
    @State private var names: [String: String]
    @State private var previous: [String: Int]
    @State private var busy = false
    @State private var issue: String?
    @State private var playlistIssue: String?

    init(data: MusicServiceState, plan: MorningPlan) {
        self.data = data
        _plan = State(initialValue: plan)
        _previous = State(initialValue: plan.limits)
        _names = State(initialValue: data.playlists ?? [:])
    }

    private var labels: [String: String] {
        names.merging(["wave": "Моя волна", "premiere": "Премьера"]) { _, name in name }
    }

    private var playlists: [String] {
        names.keys.sorted { (names[$0] ?? "") < (names[$1] ?? "") }
    }

    var body: some View {
        List {
            Section {
                Toggle("Утренние загрузки", isOn: $plan.enabled)
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(plan.time).font(.largeTitle.bold()).monospacedDigit()
                        Text("Общее время · " + (data.timezone ?? "UTC"))
                            .font(.footnote).foregroundStyle(Theme.muted)
                    }
                    Spacer()
                    Image(systemName: "sunrise.fill").font(.title).foregroundStyle(Theme.accentBright)
                }
                if plan.enabled {
                    NavigationLink { schedule } label: {
                        LabeledContent("Дни недели", value: plan.dayLabel)
                    }
                }
            } footer: {
                if data.morningConfigured == false {
                    Text("Сейчас действует стандартная очередь Discovery. Сохрани настройки, чтобы применить выбор в Musik и Telegram.")
                } else {
                    Text("Общие настройки с ботом Telegram · /morning. Изменения применятся при следующей сверке Discovery.")
                }
            }.collectionRow()
            if plan.enabled {
                Section("Источники") {
                    NavigationLink {
                        List { source("wave") }.collectionScreen("Моя волна")
                    } label: {
                        summary("Моя волна", "radio", plan.limits["wave"].map { "До \($0) за утро" } ?? "Выключено")
                    }
                    NavigationLink {
                        List { source("premiere") }.collectionScreen("Премьера")
                    } label: {
                        summary("Премьера", "sparkles", plan.limits["premiere"].map { "До \($0) за утро" } ?? "Выключено")
                    }
                    NavigationLink { playlistPicker } label: {
                        let selected = playlists.filter { plan.limits[$0] != nil }
                        summary("Плейлисты", "music.note.list", selected.isEmpty ? "Выбрать" :
                            selected.compactMap { labels[$0] }.joined(separator: ", "))
                    }
                }.collectionRow()
                Section {
                    NavigationLink {
                        List {
                            Section(plan.summary) {
                                ForEach((["wave", "premiere"] + playlists).filter { plan.limits[$0] != nil }, id: \.self) { id in
                                    LabeledContent(labels[id] ?? id, value: String(plan.limits[id] ?? 0))
                                }
                            }.collectionRow()
                        }.collectionScreen("План на утро")
                    } label: {
                        Text("До \(plan.total) треков за утро").foregroundStyle(Theme.accentBright)
                    }.disabled(plan.total == 0)
                } footer: {
                    Text(plan.total == 0 ? "Включи хотя бы один источник." :
                         "Каждый список сверяется отдельно. Повторы и треки из библиотеки пропускаются. В загрузчик попадут совпадения с Discovery.")
                }.collectionRow()
            }
            if let date = data.morningDay, let count = data.lastQueued {
                Section("Последняя сверка Discovery") {
                    if let counts = data.sourceCounts, !counts.isEmpty {
                        ForEach(counts.keys.sorted(), id: \.self) { key in
                            LabeledContent(labels[key] ?? key, value: String(counts[key] ?? 0))
                        }
                    }
                    Text("\(date) · В общей очереди · \(count)").font(.footnote)
                    if let failed = data.failedSources, !failed.isEmpty {
                        Text("Не удалось сверить · " + failed.map { labels[$0] ?? $0 }.joined(separator: ", "))
                            .font(.footnote).foregroundStyle(Theme.accentBright)
                    }
                }.collectionRow()
            }
            if let issue { Text(issue).foregroundStyle(Theme.accentBright).collectionRow() }
        }
        .collectionScreen("Утренние загрузки")
        .disabled(busy)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Сохранить") { Task { await save() } }
                    .disabled(busy || (data.morningConfigured != false && plan == data.morning) || (plan.enabled && plan.total == 0))
            }
        }
        .overlay { if busy { ProgressView() } }
        .onChange(of: app.sessionGeneration) { _, _ in dismiss() }
    }

    private func summary(_ title: String, _ symbol: String, _ detail: String) -> some View {
        Label {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                Text(detail).font(.footnote).foregroundStyle(Theme.muted).lineLimit(2)
            }
        } icon: { Image(systemName: symbol).foregroundStyle(Theme.accentBright) }
    }

    private var schedule: some View {
        List {
            Section("Дни недели") {
                Button("Каждый день") { plan.days = Array(1...7) }
                Button("По будням") { plan.days = Array(1...5) }
                ForEach(1...7, id: \.self) { day in
                    Toggle(MorningPlan.weekdays[day - 1], isOn: Binding(get: { plan.days.contains(day) }, set: { on in
                        if on { plan.days = Set(plan.days + [day]).sorted() }
                        else if plan.days.count > 1 { plan.days.removeAll { $0 == day } }
                    })).disabled(plan.days == [day])
                }
            }.collectionRow()
        }.collectionScreen("Повторять")
    }

    private func source(_ id: String) -> some View {
        Section {
            Toggle(labels[id] ?? id, isOn: Binding(get: { plan.limits[id] != nil }, set: { enabled in
                if enabled { plan.limits[id] = previous[id] ?? 10 }
                else { previous[id] = plan.limits.removeValue(forKey: id) }
            })).disabled(plan.limits.count >= 20 && plan.limits[id] == nil)
            if let count = plan.limits[id] {
                Stepper("Треков за утро · \(count)", value: Binding(
                    get: { plan.limits[id] ?? count }, set: { plan.limits[id] = $0 }
                ), in: 1...100)
            }
        }.collectionRow()
    }

    private var playlistPicker: some View {
        List {
            if let playlistIssue { Text(playlistIssue).collectionRow() }
            ForEach(playlists, id: \.self) { id in source(id) }
            Text("До 20 источников вместе с «Моей волной» и «Премьерой».").font(.footnote).collectionRow()
        }.collectionScreen("Плейлисты")
            .task { await loadPlaylists() }
            .refreshable { await loadPlaylists() }
    }

    private func loadPlaylists() async {
        do {
            let result: MusicServiceState = try await app.api.post("/api/services/yandex",
                ["action": "playlists", "revision": data.revision], timeout: 95)
            guard !Task.isCancelled, result.revision == data.revision else { return }
            names = result.playlists ?? [:]
            playlistIssue = nil
        } catch {
            if !Task.isCancelled { playlistIssue = error.localizedDescription }
        }
    }

    private func save() async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            let _: MusicServiceState = try await app.api.post("/api/services/yandex",
                ["action": "morning", "revision": data.revision, "morning": plan.payload], timeout: 95)
            dismiss()
        } catch {
            issue = (error as? APIError)?.status == 409
                ? "Настройки изменились. Открой раздел заново, чтобы увидеть актуальные значения."
                : error.localizedDescription
        }
    }
}
