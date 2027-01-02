import SwiftUI

struct MorningEdition: Decodable {
    let date: String
    let tracks: [Track]

    static func unheard(_ track: Track, starts: [Int]) -> Bool {
        track.plays == 0 && !starts.contains(track.id)
    }

    static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 3 * 3600)!
        return calendar
    }()

    static func format(_ day: Date, _ pattern: String = "yyyy-MM-dd") -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "ru_RU")
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = pattern
        return formatter.string(from: day)
    }

    static func days(through now: Date) -> [Date] {
        let last = calendar.startOfDay(for: now)
        return (-29...0).compactMap { calendar.date(byAdding: .day, value: $0, to: last) }
    }

    var summary: String {
        let n = tracks.count
        guard n > 0 else { return "Пока нет новых треков" }
        let form = RussianCount.form(n, "новый трек", "новых трека", "новых треков")
        let minutes = max(1, Int((tracks.reduce(0.0) { $0 + ($1.duration ?? 0) } / 60).rounded()))
        let time = minutes < 60 ? "\(minutes) мин" : "\(minutes / 60) ч \(String(format: "%02d", minutes % 60)) мин"
        return "\(n) \(form) · \(time)"
    }

    @MainActor
    func play(_ player: PlayerController, from track: Track? = nil, shuffle: Bool = false) {
        guard !tracks.isEmpty else { return }
        var body: [String: Any] = ["track_ids": (shuffle ? tracks.shuffled() : tracks).map(\.id),
                                   "name": "Утренний выпуск · \(date)"]
        if let track { body["start_track_id"] = track.id }
        player.play(body)
    }
}

@MainActor
final class MorningStore: ObservableObject {
    @Published private(set) var today: MorningEdition?
    @Published private(set) var failed = false
    private var request = 0

    var signature: String {
        guard let today, let last = today.tracks.last else { return "" }
        return "\(today.date)-\(today.tracks.count)-\(last.id)"
    }

    func refresh(_ api: APIClient) async {
        request += 1
        let current = request
        if today?.date != MorningEdition.format(Date()) { today = nil }
        do {
            let result: MorningEdition = try await api.get("/api/discover/morning")
            guard !Task.isCancelled, request == current else { return }
            today = result
            failed = false
        } catch {
            if !Task.isCancelled && request == current { failed = true }
        }
    }
}

struct MorningCard: View {
    @ObservedObject var store: MorningStore
    let fallbackArtist: String?
    let motion: HomeMistInput.PortraitMotion
    @ObservedObject private var photos = ArtistPhotos.shared
    @StateObject private var backdrop = RadioBackdropPresentation()
    @State private var artists: [String] = []
    @State private var titleWidth: CGFloat = 0
    @EnvironmentObject private var player: PlayerController

    private var candidates: [String] {
        let names = store.today?.tracks.compactMap(\.artist) ?? []
        return names.filter { photos.hasPhoto(for: $0) }
    }

    var body: some View {
        ZStack(alignment: .leading) {
            NavigationLink {
                MorningView(store: store)
            } label: {
                Color.clear.contentShape(Rectangle())
            }
            .accessibilityLabel("Открыть утренний выпуск")
            VStack(alignment: .leading, spacing: 16) {
                Label(MorningEdition.format(Date(), "d MMMM").uppercased(), systemImage: "sunrise.fill")
                    .font(.subheadline.bold()).tracking(1.5)
                    .foregroundStyle(Theme.accentBright)
                    .allowsHitTesting(false)
                Text("Утренний\nвыпуск")
                    .musikDisplay(40).fixedSize(horizontal: false, vertical: true)
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { titleWidth = $0 }
                    .allowsHitTesting(false)
                Text(store.today?.summary ?? (store.failed ? "Выпуск недоступен" : "Загружаем выпуск…"))
                    .font(.subheadline.weight(.medium))
                    .frame(maxWidth: max(180, titleWidth), alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .shadow(color: Theme.glass.opacity(0.85), radius: 3)
                    .allowsHitTesting(false)
                MoodLayout(spacing: 14) {
                    if let edition = store.today, !edition.tracks.isEmpty {
                        Button { edition.play(player) } label: {
                            Label("Слушать", systemImage: "play.fill")
                        }
                        .buttonStyle(PrimaryButtonStyle())
                        .disabled(player.busy)
                    }
                    NavigationLink {
                        MorningView(store: store)
                    } label: {
                        Image(systemName: "list.bullet").font(.title3.bold())
                            .frame(width: 46, height: 46)
                            .overlay(Circle().stroke(Theme.cream.opacity(0.6)))
                    }
                    .accessibilityLabel("Список треков и архив")
                }
                .padding(.top, 6)
            }
            .padding(22)
        }
        .foregroundStyle(Theme.cream)
        .background {
            RadioArtistBackdrop(presentation: backdrop, artist: artists.first ?? fallbackArtist,
                                loaded: store.today != nil, motion: motion, textEdge: 22 + max(180, titleWidth))
                .allowsHitTesting(false)
        }
        .task(id: candidates) {
            artists = Array(Set(candidates)).shuffled()
        }
        .onChange(of: backdrop.rejectedURL) { url in
            if let url, url == photos.fullURL(for: artists.first, api: ImageLoader.shared.api) {
                artists.removeFirst()
            }
        }
        .clipped()
    }
}

private struct MorningView: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.miniPlayerTop) private var miniPlayerTop
    @State private var viewportBottom: CGFloat = 0
    @ObservedObject var store: MorningStore
    @EnvironmentObject private var app: AppState
    @EnvironmentObject private var player: PlayerController
    @EnvironmentObject private var offline: OfflineStore
    @Environment(\.scenePhase) private var phase
    @State private var days = MorningEdition.days(through: Date())
    @State private var selection: Date?
    @State private var archive: MorningEdition?
    @State private var failed = false
    @State private var calendarOpen = false

    private var day: Date { selection ?? days[29] }
    private var key: String { MorningEdition.format(day) }
    private var edition: MorningEdition? {
        let value = selection == nil ? store.today : archive
        return value?.date == key ? value : nil
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("Утро").musikDisplay(38)
                    Image(systemName: "sunrise").font(.title).foregroundStyle(Theme.accentBright)
                    Spacer()
                    Button { calendarOpen = true } label: {
                        Image(systemName: "calendar").font(.title3)
                            .frame(width: 44, height: 44).background(.white.opacity(0.09), in: Circle())
                    }
                    .accessibilityLabel("Выбрать дату")
                }
                dateStrip
                Divider().padding(.vertical, 4)
                Text((selection == nil ? "Сегодня, " : "") + MorningEdition.format(day, "d MMMM"))
                    .font(.display(26)).lineLimit(1).minimumScaleFactor(0.75)
                if let edition {
                    Text(edition.summary).foregroundStyle(Theme.muted)
                    if !edition.tracks.isEmpty {
                        controls(edition).padding(.bottom, 6)
                        ForEach(edition.tracks) { track in
                            TrackRow(track: track, unheard: MorningEdition.unheard(track, starts: player.recentStarts)) {
                                edition.play(player, from: track)
                            }
                        }
                    }
                } else if selection == nil ? store.failed : failed {
                    Button("Не удалось загрузить. Повторить") { Task { await load() } }
                        .buttonStyle(ChipButtonStyle())
                } else {
                    ProgressView()
                }
            }
            .padding(.horizontal, 18).padding(.bottom, 28)
        }
        .contentMargins(.bottom, MiniPlayerLayout.overlap(viewportBottom: viewportBottom, playerTop: miniPlayerTop))
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.frame(in: .global).maxY - proxy.safeAreaInsets.bottom
        } action: { viewportBottom = $0 }
        .foregroundStyle(Theme.cream)
        .background(Theme.backdrop)
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await load() }
        .task(id: day) { await load() }
        .task(id: phase) {
            guard phase == .active else { return }
            while !Task.isCancelled {
                let updated = MorningEdition.days(through: Date())
                if days != updated {
                    days = updated
                    if let selection, !days.contains(selection) { self.selection = nil }
                }
                try? await Task.sleep(nanoseconds: 60_000_000_000)
                if !Task.isCancelled && selection == nil { await load() }
            }
        }
        .sheet(isPresented: $calendarOpen) {
            DatePicker("Дата выпуска", selection: Binding(get: { day }, set: {
                select(MorningEdition.calendar.startOfDay(for: $0))
                calendarOpen = false
            }), in: days[0]...days[29], displayedComponents: .date)
            .datePickerStyle(.graphical).tint(Theme.accent).padding()
            .environment(\.locale, Locale(identifier: "ru_RU"))
            .environment(\.timeZone, MorningEdition.calendar.timeZone)
            .presentationDetents([.medium, .large])
        }
    }

    private var dateStrip: some View {
        let index = days.firstIndex(of: day) ?? 29
        let end = 29 - ((29 - index) / 7) * 7
        let dates = Array(days[max(0, end - 6)...max(6, end)])
        return ViewThatFits(in: .horizontal) {
            if typeSize < .xLarge {
                HStack(spacing: 3) { dateButtons(dates, fill: true) }
            }
            MoodLayout(spacing: 3) { dateButtons(dates, fill: false) }
        }
    }

    private func dateButtons(_ dates: [Date], fill: Bool) -> some View {
        ForEach(dates, id: \.self) { date in
            Button { select(date) } label: {
                VStack(spacing: 6) {
                    Text(MorningEdition.format(date, "EE").capitalized).font(.subheadline)
                    Text(MorningEdition.format(date, "d")).font(.headline)
                }
                .frame(minWidth: 44, maxWidth: fill ? .infinity : nil)
                .padding(.vertical, 10)
                .background(day == date ? Theme.accent : .clear, in: Capsule())
                .foregroundStyle(day == date ? Theme.onAccent : Theme.cream)
                .tapTarget()
            }
            .accessibilityAddTraits(day == date ? .isSelected : [])
        }
    }

    private func controls(_ issue: MorningEdition) -> some View {
        MoodLayout(spacing: 10) {
            Button { issue.play(player) } label: {
                Label("Слушать всё", systemImage: "play.fill")
            }.buttonStyle(PrimaryButtonStyle()).disabled(player.busy)
            Button { issue.play(player, shuffle: true) } label: {
                Image(systemName: "shuffle").frame(width: 46, height: 46).background(.white.opacity(0.1), in: Circle())
            }.accessibilityLabel("Перемешать").disabled(player.busy)
            Button {
                issue.tracks.forEach { offline.save($0) }
                AppToast.show("Выпуск добавлен в загрузки")
            } label: {
                Image(systemName: "arrow.down.circle").font(.title2).frame(width: 44, height: 44)
            }.accessibilityLabel("Сохранить выпуск на телефон")
        }
    }

    private func select(_ date: Date) {
        guard date != day else { return }
        failed = false
        archive = nil
        selection = date == days[29] ? nil : date
    }

    @MainActor private func load() async {
        guard selection != nil else { await store.refresh(app.api); return }
        let requested = key
        failed = false
        do {
            let result: MorningEdition = try await app.api.get("/api/discover/morning",
                query: [URLQueryItem(name: "date", value: requested)])
            if !Task.isCancelled && key == requested { archive = result }
        } catch {
            if !Task.isCancelled && key == requested { failed = true }
        }
    }
}
