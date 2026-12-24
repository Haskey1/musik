import SwiftUI

/// Personal listening history, including music started outside radio.
struct ListeningStatisticsSection: View {
    @EnvironmentObject var app: AppState
    @State private var statistics: ListeningStatistics?
    @State private var yearly = false
    @State private var loading = false
    @State private var error: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                if let statistics {
                    Picker("Период", selection: $yearly) {
                        Text("Неделя").tag(false)
                        Text("Год").tag(true)
                    }
                    .pickerStyle(.segmented)
                    period(yearly ? statistics.yearly : statistics.weekly,
                           title: yearly ? "\(statistics.year) год" : "Последние 7 дней")
                } else if loading {
                    ProgressView().frame(maxWidth: .infinity).padding(.top, 40)
                }
                if let error {
                    VStack(alignment: .leading, spacing: 12) {
                        Text(error).foregroundStyle(Theme.muted)
                        Button("Попробовать снова") { Task { await load() } }
                            .buttonStyle(ChipButtonStyle())
                    }
                }
            }
            .padding(16)
            .frame(maxWidth: 720)
            .frame(maxWidth: .infinity)
        }
        .collectionScreen("Статистика")
        .task { await load() }
        .refreshable { await load() }
    }

    private func period(_ data: ListeningPeriod, title: String) -> some View {
        let rate = Int((data.finishRate * 100).rounded())
        let peak = max(1, data.tracks.map(\.count).max() ?? 0)
        return VStack(alignment: .leading, spacing: 15) {
            CollectionHero(icon: "headphones", label: title,
                           title: CollectionStyle.duration(data.listenedSeconds),
                           detail: "Запусков · \(data.plays)     Дослушано · \(rate)%", motif: .wave)
            if data.plays == 0 {
                Label("Включи музыку — здесь появится твоя статистика", systemImage: "music.note")
                    .foregroundStyle(Theme.muted).padding(.vertical, 12)
            }
            if !data.tracks.isEmpty {
                Text("Чаще всего слушал").font(.title3.bold())
                VStack(spacing: 0) {
                    ForEach(data.tracks) { track in
                        Button {
                            app.player.play(["track_id": track.trackId, "name": track.title])
                        } label: {
                            HStack(spacing: 12) {
                                ArtworkView(trackId: track.trackId, size: 96, fallback: track.title, cornerRadius: 9)
                                    .frame(width: 44, height: 44)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(track.title).font(.subheadline.weight(.semibold))
                                    Text(track.artist).font(.caption).foregroundStyle(Theme.muted)
                                    ProgressView(value: Double(track.count), total: Double(peak))
                                        .tint(Theme.accentBright).accessibilityHidden(true)
                                }
                                Text("\(track.count)").font(.subheadline.monospacedDigit())
                                    .foregroundStyle(Theme.accentBright)
                                    .accessibilityLabel("Прослушиваний: \(track.count)")
                            }
                            .multilineTextAlignment(.leading)
                            .padding(12)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .collectionPanel()
            }
            if !data.artists.isEmpty {
                Text("Артисты").font(.title3.bold())
                MoodLayout {
                    ForEach(data.artists, id: \.artist) { artist in
                        NavigationLink(value: Route.artist(artist.artist)) {
                            Text("\(artist.artist) · \(artist.count)")
                                .font(.subheadline).padding(.horizontal, 12).padding(.vertical, 10)
                                .collectionPanel()
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private func load() async {
        guard !loading else { return }
        loading = true
        defer { loading = false }
        do {
            statistics = try await app.api.listeningStatistics()
            error = nil
        } catch let failure as APIError where failure.isNotFound {
            error = "Для статистики нужно обновить сервер musik до версии с поддержкой истории прослушиваний."
        } catch {
            self.error = "Не удалось загрузить статистику. \(error.localizedDescription)"
        }
    }
}
