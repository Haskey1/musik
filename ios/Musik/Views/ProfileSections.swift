import SwiftUI
import UIKit

/// One screen per profile section; `Route.profile` lands here.
struct ProfileSectionView: View {
    let section: ProfileSection

    var body: some View {
        Group {
            switch section {
            case .taste: TasteSection()
            case .statistics: ListeningStatisticsSection()
            case .playback: PlaybackSection()
            case .storage: StorageSection()
            case .hidden: HiddenSection()
            case .share: ShareSection()
            case .server: ServerSection()
            case .replacements: TrackReplacementsView()
            case .services: MusicServicesView()
            }
        }
        .toolbar(.visible, for: .navigationBar)
    }
}

private extension View {
    func profileScreen(_ title: String) -> some View {
        self.listStyle(.insetGrouped)
            .frame(maxWidth: 720)
            .frame(maxWidth: .infinity)
            .collectionScreen(title)
    }
}

// MARK: - Taste

private struct TasteSection: View {
    @EnvironmentObject var app: AppState
    @EnvironmentObject var player: PlayerController
    @State private var profile: Profile?
    @State private var exploreLo = 0.1
    @State private var exploreHi = 0.4
    @State private var saving = false
    @State private var loadError: String?

    var body: some View {
        List {
            CollectionHero(icon: "dot.radiowaves.left.and.right", label: "Радио",
                           title: "Музыкальный вкус",
                           detail: Labels.maturity(profile?.maturity ?? player.maturity),
                           progress: profile?.confidence)
                .collectionHeaderRow()
            Section {
                VStack(alignment: .leading, spacing: 12) {
                    Text(profile?.maturity == "ready"
                         ? "Радио учитывает, что ты дослушиваешь, пропускаешь и отмечаешь как любимое."
                         : "Слушай и отмечай любимое — так радио запоминает твой вкус.")
                        .font(.subheadline).foregroundStyle(Theme.muted)
                    if let p = profile {
                        metric("\(p.nPositive ?? 0)", label: "Лайки")
                        metric("\(p.nNegative ?? 0)", label: "Пропуски")
                        metric(percent(p.exploreRatio ?? 0), label: "Нового сейчас")
                    } else if let loadError {
                        Text(loadError).font(.caption).foregroundStyle(Theme.muted)
                        Button("Попробовать снова") { Task { await load() } }
                    } else {
                        ProgressView()
                    }
                }
                .padding(.vertical, 6)
            }
            .collectionRow()
            if let rotation = profile?.adaptiveRotation, let mood = profile?.autoMood {
                Section {
                    Toggle("Реже повторять песни и артистов", isOn: Binding(
                        get: { rotation }, set: { updateRadio(rotation: $0) }
                    ))
                    Toggle("Подстраивать настроение", isOn: Binding(
                        get: { mood }, set: { updateRadio(mood: $0) }
                    ))
                    if mood {
                        Text("Радио учитывает последние два часа. Песни, которые ты выбираешь сам, влияют сильнее.")
                            .font(.footnote).foregroundStyle(Theme.muted)
                        Button("Сбросить настроение") { updateRadio(reset: true) }
                    }
                } header: { Text("Моё радио") }
                  footer: { Text("Изменения применятся при следующем подборе треков.") }
                .disabled(saving)
                .collectionRow()
            }
            if profile != nil {
                Section {
                    Text("Знакомое — похожее на лайки. Новое — соседнее, забытое и случайное.")
                        .font(.subheadline).foregroundStyle(Theme.muted)
                    ExploreBalance(low: exploreLo, high: exploreHi)
                    bound("не меньше", value: $exploreLo, range: 0...0.6)
                        .onChange(of: exploreLo) { value in
                            if value >= exploreHi { exploreHi = min(0.8, value + 0.05) }
                        }
                    bound("не больше", value: $exploreHi, range: 0.1...0.8)
                        .onChange(of: exploreHi) { value in
                            if value <= exploreLo { exploreLo = max(0, value - 0.05) }
                        }
                    Text("Нового будет от \(percent(exploreLo)) до \(percent(exploreHi))")
                        .font(.caption).foregroundStyle(Theme.muted)
                    Button(saving ? "Сохраняю…" : "Сохранить") {
                        saving = true
                        app.perform {
                            defer { saving = false }
                            try await app.api.saveExploreBounds(lo: exploreLo, hi: exploreHi)
                            await load()
                            app.show("Настройки радио сохранены")
                        }
                    }
                    .disabled(saving)
                } header: { Text("Сколько нового в радио") }
                .collectionRow()
            }
            if let top = profile?.topArtists, !top.isEmpty {
                Section("Часто играет") {
                    ForEach(top, id: \.artist) { a in
                        NavigationLink(value: Route.artist(a.artist)) { Text(a.artist) }
                    }
                }
                .collectionRow()
            }
            Section {
                NavigationLink(value: Route.profile(.statistics)) {
                    Label("За неделю и год", systemImage: "chart.bar.fill")
                }
            } header: { Text("Статистика прослушиваний") }
            .collectionRow()
        }
        .profileScreen("Радио")
        .refreshable { await load() }
        .task { await load() }
    }

    private func updateRadio(rotation: Bool? = nil, mood: Bool? = nil, reset: Bool = false) {
        guard !saving else { return }
        saving = true
        app.perform {
            defer { saving = false }
            try await app.api.saveRadioAdaptation(rotation: rotation, mood: mood, reset: reset)
            if let rotation { profile?.adaptiveRotation = rotation }
            if let mood { profile?.autoMood = mood }
            if reset || mood == false { player.clearRadioMood() }
            if reset { app.show("Настроение сброшено") }
        }
    }

    private func metric(_ value: String, label: String) -> some View {
        LabeledContent(label) {
            Text(value).monospacedDigit().foregroundStyle(Theme.accentBright)
        }
    }

    private func bound(_ title: String, value: Binding<Double>, range: ClosedRange<Double>) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(title)
                Spacer()
                Text(percent(value.wrappedValue)).monospacedDigit()
            }
            .font(.subheadline)
            Slider(value: value, in: range, step: 0.05).tint(Theme.accent)
                .accessibilityLabel(title == "не меньше" ? "Минимум нового в радио" : "Максимум нового в радио")
        }
    }

    private func percent(_ value: Double) -> String { "\(Int((value * 100).rounded()))%" }

    private func load() async {
        do {
            let p = try await app.api.profile()
            profile = p
            exploreLo = min(0.6, max(0, p.exploreLo ?? 0.1))
            exploreHi = min(0.8, max(exploreLo + 0.05, p.exploreHi ?? 0.4))
            loadError = nil
        } catch {
            loadError = "Не удалось загрузить профиль. \(error.localizedDescription)"
        }
    }
}

// MARK: - Playback

private struct PlaybackSection: View {
    @EnvironmentObject var app: AppState
    @State private var mobileStream = Settings.shared.mobileStream
    @State private var haptics = Settings.shared.haptics
    @State private var crossfadeEnabled = Settings.shared.crossfadeEnabled
    @State private var crossfadeSeconds = Double(Settings.shared.crossfadeSeconds)
    @State private var crossfadeKeepAlbums = Settings.shared.crossfadeKeepAlbums

    var body: some View {
        List {
            CollectionHero(icon: "waveform", label: "Переходы",
                           title: crossfadeEnabled ? "Плавная смена" : "Без наложения",
                           detail: crossfadeEnabled ? "Кроссфейд · \(Int(crossfadeSeconds)) с" : "Кроссфейд выключен",
                           motif: .fade)
                .collectionHeaderRow()
            Section {
                Toggle("Мобильный поток (AAC/MP3)", isOn: $mobileStream)
                    .onChange(of: mobileStream) { app.settings.mobileStream = $0 }
            } header: {
                Text("Качество")
            } footer: {
                Text("Сервер отдаёт перекодированную версию, если она готова, иначе — оригинал. Выключи, чтобы всегда слушать оригинал (FLAC и т. п.).")
            }
            .collectionRow()

            Section {
                Toggle("Кроссфейд", isOn: $crossfadeEnabled)
                    .onChange(of: crossfadeEnabled) { app.settings.crossfadeEnabled = $0 }
                if crossfadeEnabled {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("Длительность")
                            Spacer()
                            Text("\(Int(crossfadeSeconds)) с").foregroundStyle(Theme.muted).monospacedDigit()
                        }
                        CrossfadeDiagram(seconds: crossfadeSeconds)
                        Slider(value: $crossfadeSeconds, in: 1...12, step: 1)
                            .onChange(of: crossfadeSeconds) { app.settings.crossfadeSeconds = Int($0) }
                    }
                    Toggle("Альбомы без наложения", isOn: $crossfadeKeepAlbums)
                        .onChange(of: crossfadeKeepAlbums) { app.settings.crossfadeKeepAlbums = $0 }
                }
            } header: {
                Text("Переходы между треками")
            } footer: {
                Text("Конец трека плавно перетекает в начало следующего. «Альбомы без наложения» оставляет переходы внутри одного альбома без паузы и без наложения. Вручную переключённый трек сменяется сразу.")
            }
            .collectionRow()

            Section {
                Toggle("Тактильный отклик", isOn: $haptics)
                    .onChange(of: haptics) { app.settings.haptics = $0 }
            } header: {
                Text("Вибрация")
            } footer: {
                Text("Лёгкая вибрация при лайке, снятии лайка и дизлайке. Если её нет совсем, проверь в настройках iPhone: «Звуки, тактильные сигналы» → «Системные тактильные сигналы».")
            }
            .collectionRow()
        }
        .profileScreen("Воспроизведение")
    }
}

// MARK: - Storage

private struct OpenSavedTracksKey: EnvironmentKey {
    static let defaultValue: (() -> Void)? = nil
}

extension EnvironmentValues {
    var openSavedTracks: (() -> Void)? {
        get { self[OpenSavedTracksKey.self] }
        set { self[OpenSavedTracksKey.self] = newValue }
    }
}

private struct StorageSection: View {
    @Environment(\.openSavedTracks) private var openSavedTracks
    @EnvironmentObject var app: AppState
    @EnvironmentObject var offline: OfflineStore
    @State private var prefetchNext = Settings.shared.prefetchNext
    @State private var confirmClear = false

    var body: some View {
        List {
            CollectionHero(icon: "internaldrive", label: "Память устройства",
                           title: formatBytes(offline.totalBytes),
                           detail: "\(offline.saved.count) \(tracksWord(offline.saved.count)) на устройстве",
                           motif: .storage)
                .collectionHeaderRow()
            Section {
                Toggle("Сохранять лайкнутые на телефон", isOn: $offline.autoSaveFavorites)
                    .onChange(of: offline.autoSaveFavorites) { on in
                        if on { Task { await app.refreshFavorites() } }
                    }
                Toggle("Подгружать следующие треки", isOn: $prefetchNext)
                    .onChange(of: prefetchNext) { app.settings.prefetchNext = $0 }
            } header: {
                Text("Автоскачивание")
            } footer: {
                Text("Первое: любимые треки сами скачиваются на телефон (и удаляются, когда снимаешь ♥). Второе: два следующих трека загружаются заранее, чтобы музыка не обрывалась при плохой связи. Выключи — приложение качает только то, что ты сохранил сам.")
            }
            .collectionRow()

            Section {
                if let openSavedTracks {
                    Button(action: openSavedTracks) {
                        Label("Сохранённые", systemImage: "arrow.down.circle")
                    }
                }
                Button("Удалить все сохранённые", role: .destructive) { confirmClear = true }
                    .disabled(offline.saved.isEmpty)
            } header: {
                Text("Память")
            } footer: {
                Text("Без интернета радио само переключается на сохранённые треки, а когда связь вернётся — обратно на онлайн-радио.")
            }
            .collectionRow()
        }
        .profileScreen("Загрузки и память")
        .confirmationDialog("Удалить все сохранённые треки с телефона?", isPresented: $confirmClear,
                            titleVisibility: .visible) {
            Button("Удалить", role: .destructive) { offline.removeAll() }
        }
    }
}

// MARK: - Hidden

private struct HiddenSection: View {
    @EnvironmentObject var app: AppState
    @State private var rules: [RadioRule] = []
    @State private var loaded = false
    @State private var failed = false

    var body: some View {
        List {
            CollectionHero(icon: "eye.slash", label: "Правила радио",
                           title: rulesTitle,
                           detail: "Треки, альбомы и артисты", motif: .hidden)
                .collectionHeaderRow()
            Section {
                if failed {
                    Button("Загрузить правила ещё раз") { Task { await load() } }
                }
                ForEach(rules) { rule in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(ruleTitle(rule)).lineLimit(1)
                            Text(rule.action == "block" ? "скрыто" : "реже")
                                .font(.caption)
                                .foregroundStyle(rule.action == "block" ? Theme.accent : Theme.muted)
                        }
                        Spacer()
                        Button("Вернуть") { app.perform { try await unhide(rule) } }
                            .buttonStyle(.borderless)
                    }
                    .swipeActions {
                        Button { app.perform { try await unhide(rule) } } label: {
                            Label("Вернуть", systemImage: "arrow.uturn.backward")
                        }
                    }
                }
            } footer: {
                Text("Скрыть трек или артиста — в меню трека или «⋯» в плеере.")
            }
            .collectionRow()
        }
        .profileScreen("Скрыто и реже")
        .refreshable { await load() }
        .task { await load() }
    }

    private func load() async {
        let result = try? await app.api.rules()
        failed = result == nil
        if let r = result {
            rules = r.filter { ["artist", "track", "song", "album"].contains($0.targetType) }
        }
        loaded = true
    }

    private var rulesTitle: String {
        if failed { return "Правила недоступны" }
        if !loaded { return "Загрузка…" }
        return rules.isEmpty ? "Нет ограничений" : "Правила · \(rules.count)"
    }

    private func ruleTitle(_ rule: RadioRule) -> String {
        switch rule.targetType {
        case "artist": return "Артист: \(rule.targetKey)"
        case "album": return "Альбом: \(rule.targetKey.replacingOccurrences(of: "|", with: " — "))"
        default: return "Трек"
        }
    }

    private func unhide(_ rule: RadioRule) async throws {
        try await app.api.deleteRule(rule.ruleId)
        rules.removeAll { $0.id == rule.id }
        app.show("Вернул")
    }
}

// MARK: - Share radio

private struct ShareSection: View {
    @EnvironmentObject var app: AppState
    @State private var shares: [ShareLink] = []
    @State private var sharesIssue: LoadIssue?
    @State private var sharesLoaded = false
    @State private var sharesLoading = false
    @State private var shareItem: ShareItem?

    var body: some View {
        List {
            CollectionHero(icon: "waveform", label: "Эфир для друзей",
                           title: "Твоё радио", detail: "Слушатели не влияют на твой вкус", motif: .broadcast)
                .collectionHeaderRow()
            Section {
                if let sharesIssue {
                    Button(sharesIssue.message + " · Повторить") { Task { await loadShares() } }
                } else if !sharesLoaded {
                    ProgressView()
                } else if shares.isEmpty {
                    EmptyHint(text: "Ссылок пока нет")
                }
                ForEach(shares) { share in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(share.name ?? "musik radio").font(.subheadline.weight(.semibold))
                        Text(share.url).font(.caption.monospaced()).foregroundStyle(Theme.muted).lineLimit(1)
                        Text("Слушали: \(share.listenCount ?? 0)").font(.caption2).foregroundStyle(Theme.muted)
                    }
                    .swipeActions {
                        Button(role: .destructive) {
                            app.perform { try await revoke(share) }
                        } label: { Label("Отозвать", systemImage: "trash") }
                    }
                    .contextMenu {
                        Button {
                            UIPasteboard.general.string = share.url
                            app.show("Скопировано")
                        } label: { Label("Копировать", systemImage: "doc.on.doc") }
                        if let url = URL(string: share.url) {
                            Button { shareItem = ShareItem(url: url) } label: {
                                Label("Поделиться", systemImage: "square.and.arrow.up")
                            }
                        }
                        Button(role: .destructive) {
                            app.perform { try await revoke(share) }
                        } label: { Label("Отозвать", systemImage: "trash") }
                    }
                }
                Button {
                    app.perform { try await createShare() }
                } label: {
                    Label("Новая ссылка на эфир", systemImage: "plus.circle")
                }
            } footer: {
                Text("Непрерывный MP3-эфир для VLC или браузера. Долгое нажатие — копировать, свайп — отозвать.")
            }
            .collectionRow()
        }
        .profileScreen("Поделиться радио")
        .refreshable { await loadShares() }
        .task { await loadShares() }
        .sheet(item: $shareItem) { item in
            ActivityView(items: [item.url]).presentationDetents([.medium, .large])
        }
    }

    private func loadShares() async {
        guard !sharesLoading else { return }
        sharesLoading = true
        defer { sharesLoading = false }
        let result = await loadResult { try await app.api.shares() }
        guard !Task.isCancelled else { return }
        if let value = try? result.get() {
            shares = value
            sharesLoaded = true
        }
        sharesIssue = result.loadIssue
    }

    private func createShare() async throws {
        let created = try await app.api.createShare()
        await loadShares()
        if let raw = created.url {
            UIPasteboard.general.string = raw
            app.show("Ссылка скопирована")
            if let url = URL(string: raw) { shareItem = ShareItem(url: url) }
        }
    }

    private func revoke(_ share: ShareLink) async throws {
        try await app.api.revokeShare(share.token)
        shares.removeAll { $0.token == share.token }
        app.show("Ссылка отозвана")
    }
}

// MARK: - Server & account

private struct ServerSection: View {
    @EnvironmentObject var app: AppState
    @State private var health: Health?
    @State private var confirmLogout = false

    var body: some View {
        List {
            CollectionHero(icon: "network", label: "Соединение",
                           title: health == nil ? "Сервер Musik" : "Сервер доступен",
                           detail: "Версия приложения · " + appVersion, motif: .server)
                .collectionHeaderRow()
            Section("Сервер") {
                LabeledContent("Адрес", value: app.settings.baseURL)
                if let h = health {
                    LabeledContent("Версия", value: [h.version, h.apiVersion].compactMap { $0 }.joined(separator: " · "))
                    if let n = h.tracks { LabeledContent("Треков", value: "\(n)") }
                }
            }
            .collectionRow()
            Section {
                Button("Выйти", role: .destructive) { confirmLogout = true }
            }
            .collectionRow()
        }
        .profileScreen("Сервер и аккаунт")
        .refreshable { health = try? await app.api.health() }
        .task { health = try? await app.api.health() }
        .confirmationDialog("Выйти из аккаунта?", isPresented: $confirmLogout, titleVisibility: .visible) {
            Button("Выйти", role: .destructive) { Task { await app.logout() } }
        }
    }

    private var appVersion: String {
        let info = Bundle.main.infoDictionary
        let v = info?["CFBundleShortVersionString"] as? String ?? "?"
        let b = info?["CFBundleVersion"] as? String ?? "?"
        return "\(v) (\(b))"
    }
}

private struct ExploreBalance: View {
    let low: Double
    let high: Double

    var body: some View {
        VStack(spacing: 8) {
            HStack {
                Text("Знакомое")
                Spacer()
                Text("Новое").foregroundStyle(Theme.accentBright)
            }
            .font(.caption.weight(.semibold))
            GeometryReader { proxy in
                HStack(spacing: 0) {
                    Theme.muted.frame(width: proxy.size.width * CGFloat(1 - high))
                    LinearGradient(colors: [Theme.muted, Theme.accentBright],
                                   startPoint: .leading, endPoint: .trailing)
                    Theme.accentBright.frame(width: proxy.size.width * CGFloat(low))
                }
            }
            .frame(height: 10)
            .clipShape(Capsule())
        }
        .accessibilityHidden(true)
    }
}

private struct CrossfadeDiagram: View {
    let seconds: Double

    var body: some View {
        VStack(spacing: 6) {
            Canvas { context, size in
                let half = size.width / 2
                let overlap = half * CGFloat(seconds / 16)
                for incoming in [false, true] {
                    let edge = incoming ? size.width : 0
                    let from = incoming ? half + overlap : half - overlap
                    let to = incoming ? half - overlap : half + overlap
                    var curve = Path()
                    curve.move(to: CGPoint(x: edge, y: 3))
                    curve.addLine(to: CGPoint(x: from, y: 3))
                    curve.addCurve(to: CGPoint(x: to, y: size.height - 2),
                                   control1: CGPoint(x: half, y: 3),
                                   control2: CGPoint(x: half, y: size.height - 2))
                    let color = incoming ? Theme.accentBright : Theme.cream
                    context.stroke(curve, with: .color(color), lineWidth: 2)
                    curve.addLine(to: CGPoint(x: edge, y: size.height))
                    curve.closeSubpath()
                    context.fill(curve, with: .color(color.opacity(0.13)))
                }
            }
            .frame(height: 52)
            HStack {
                Text("Текущий")
                Spacer()
                Text("Следующий").foregroundStyle(Theme.accentBright)
            }
            .font(.caption)
        }
        .padding(.top, 8)
        .accessibilityHidden(true)
    }
}
