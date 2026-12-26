import SwiftUI

/// «Сохранённые»: tracks kept on the phone, playable without a connection.
struct DownloadsView: View {
    @EnvironmentObject var app: AppState
    @EnvironmentObject var player: PlayerController
    @EnvironmentObject var offline: OfflineStore

    let open: (Route) -> Void
    @Environment(\.dynamicTypeSize) private var typeSize

    static func emptyHint(autoSave: Bool) -> String {
        let manual = "Открой меню трека и выбери «Сохранить на телефон»."
        return autoSave ? manual + " Любимые треки сохраняются автоматически." : manual
    }

    var body: some View {
        let items = offline.savedTracks
        List {
            Section {
                VStack(spacing: 10) {
                    CollectionHeader(title: "Сохранённые") {
                        Button { open(.savedSearch) } label: { Image(systemName: "magnifyingglass").tapTarget() }
                            .accessibilityLabel("Поиск в сохранённых")
                    }
                    Button { open(.profile(.storage)) } label: {
                        CollectionHero(icon: "arrow.down.circle", label: "Доступно без сети",
                                       title: "\(items.count.formatted()) \(tracksWord(items.count))",
                                       detail: items.isEmpty ? "Настроить загрузки" :
                                         CollectionStyle.savedSummary(items, bytes: offline.totalBytes),
                                       motif: .stack, linked: true)
                    }
                    if !items.isEmpty { controls(items) }
                }
                .collectionHeaderRow()
            }
            if !player.networkUp || app.offlineLaunch {
                Label("Нет связи — доступны только сохранённые треки", systemImage: "wifi.slash")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Theme.accentBright)
                    .listRowBackground(Color.clear)
            }

            Section {
                if items.isEmpty {
                    EmptyHint(text: Self.emptyHint(autoSave: offline.autoSaveFavorites))
                        .listRowBackground(Color.clear)
                } else {
                    ForEach(Array(items.enumerated()), id: \.element.id) { i, s in
                        TrackRow(track: s.track, showsFavoriteAtTrailingEdge: true) {
                            play(items, at: i, shuffle: false)
                        }
                            .swipeActions {
                                Button(role: .destructive) { offline.remove(s.id) } label: {
                                    Label("Удалить", systemImage: "trash")
                                }
                            }
                            .collectionTrackRow()
                    }
                }
            } header: {
                if !items.isEmpty {
                    Text("Недавно сохранены").font(.headline).textCase(nil).foregroundStyle(Theme.cream)
                }
            }

            if !offline.downloading.isEmpty {
                Section {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text("Загружается: \(offline.downloading.count)").foregroundStyle(Theme.muted)
                    }
                }
                .collectionRow()
            }
        }
        .listStyle(.insetGrouped)
        .resetScrollOnReselect(tab: 2)
        .collectionScreen("Сохранённые", root: true)
    }

    private func controls(_ items: [SavedTrack]) -> some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: 10)) : AnyLayout(HStackLayout(spacing: 10))
        return layout {
            Button { play(items, at: 0, shuffle: false) } label: {
                Label("Играть", systemImage: "play.fill")
            }
            .buttonStyle(PrimaryButtonStyle())
            Button { play(items, at: 0, shuffle: true) } label: {
                Label("Перемешать", systemImage: "shuffle")
            }
            .buttonStyle(ChipButtonStyle())
        }
    }

    private func play(_ items: [SavedTrack], at index: Int, shuffle: Bool) {
        player.playOffline(items.map(\.track), startAt: index, shuffle: shuffle)
    }
}
