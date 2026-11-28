import SwiftUI

/// «Сохранённые»: tracks kept on the phone, playable without a connection.
struct DownloadsView: View {
    @EnvironmentObject var app: AppState
    @EnvironmentObject var player: PlayerController
    @EnvironmentObject var offline: OfflineStore

    var body: some View {
        let items = offline.savedTracks
        List {
            if !items.isEmpty {
                Text("\(items.count) \(tracksWord(items.count)) · \(formatBytes(offline.totalBytes))")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Theme.muted)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 0, trailing: 16))
            }
            if !player.networkUp || app.offlineLaunch {
                Label("Нет связи — доступны только сохранённые треки", systemImage: "wifi.slash")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Theme.accentBright)
                    .listRowBackground(Color.clear)
            }

            Section {
                if items.isEmpty {
                    EmptyHint(text: "Пока пусто. Жми ↓ у трека или ставь ♥ — лайкнутые сохраняются сами.")
                        .listRowBackground(Color.clear)
                } else {
                    HStack(spacing: 10) {
                        Button { play(items, at: 0, shuffle: false) } label: {
                            Label("Играть", systemImage: "play.fill")
                        }
                        .buttonStyle(PrimaryButtonStyle())
                        Button { play(items, at: 0, shuffle: true) } label: {
                            Label("Перемешать", systemImage: "shuffle")
                        }
                        .buttonStyle(ChipButtonStyle())
                    }
                    .listRowBackground(Color.clear)

                    ForEach(Array(items.enumerated()), id: \.element.id) { i, s in
                        TrackRow(track: s.track, carded: true, showsMenu: true, unlikable: true) {
                            play(items, at: i, shuffle: false)
                        }
                            .swipeActions {
                                Button(role: .destructive) { offline.remove(s.id) } label: {
                                    Label("Удалить", systemImage: "trash")
                                }
                            }
                            .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                    }
                }
            }

            if !offline.downloading.isEmpty {
                Section {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text("Загружается: \(offline.downloading.count)").foregroundStyle(Theme.muted)
                    }
                }
            }

        }
        .listStyle(.plain)
        .resetScrollOnReselect(tab: 2)
        .scrollContentBackground(.hidden)
        .background(Theme.backdrop)
        .toolbarBackground(.hidden, for: .navigationBar)
        .navigationTitle("Сохранённые")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                NavigationLink(value: Route.savedSearch) {
                    Label("Поиск в сохранённых", systemImage: "magnifyingglass")
                        .labelStyle(.iconOnly)
                }
            }
        }
    }

    private func play(_ items: [SavedTrack], at index: Int, shuffle: Bool) {
        player.playOffline(items.map(\.track), startAt: index, shuffle: shuffle)
    }

    private func tracksWord(_ n: Int) -> String {
        let m10 = n % 10, m100 = n % 100
        if m10 == 1 && m100 != 11 { return "трек" }
        if (2...4).contains(m10) && !(12...14).contains(m100) { return "трека" }
        return "треков"
    }
}
