import SwiftUI

struct TrackShareView: View {
    @EnvironmentObject private var app: AppState
    @EnvironmentObject private var player: PlayerController
    @Environment(\.dismiss) private var dismiss
    let track: Track

    private struct Preview: Decodable, Identifiable {
        let url: URL
        var id: URL { url }
    }

    @State private var start = 0.0
    @State private var peaks: [Double] = []
    @State private var preview: Preview?
    @State private var creating = false
    @State private var failed = false

    private var duration: Double {
        max(0, track.duration ?? (player.current?.id == track.id ? player.clock.duration : 0))
    }

    private var lastStart: Double { max(0, ceil(duration) - 1) }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    ArtworkView(trackId: track.id, size: 256, fallback: track.displayTitle, cornerRadius: 16)
                        .frame(width: 144, height: 144)
                    VStack {
                        Text(track.displayTitle).font(.title2.bold())
                        Text(track.subtitle).foregroundStyle(.secondary)
                    }
                    if lastStart > 0 {
                        picker
                    }
                    Text("По ссылке любой сможет слушать до 30 секунд трека без входа. Ссылка действует 30 дней.")
                        .font(.footnote).foregroundStyle(.secondary)
                    if failed {
                        Text("Не удалось создать фрагмент. Попробуйте ещё раз или отправьте обычную ссылку.")
                            .font(.callout)
                    }
                    Button {
                        creating = true
                        failed = false
                    } label: {
                        Label(creating ? "Готовим фрагмент…" : "Поделиться фрагментом",
                              systemImage: "square.and.arrow.up")
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.borderedProminent)
                    if let url = app.shareURL(track: track) {
                        SwiftUI.ShareLink(item: url) {
                            Text("Ссылка без аудио").frame(minHeight: 44)
                        }
                    }
                }
                .disabled(creating)
                .multilineTextAlignment(.center)
                .padding()
            }
            .navigationTitle("Поделиться")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Закрыть") { dismiss() }
                }
            }
        }
        .tint(.accentColor)
        .sheet(item: $preview) { ActivityView(items: [$0.url]) }
        .task(id: creating) {
            guard creating else { return }
            defer { creating = false }
            do {
                let result: Preview = try await app.api.post("/api/share/track",
                    ["track_id": track.id, "start": Int(start)], timeout: 35)
                if !Task.isCancelled { preview = result }
            } catch {
                if !Task.isCancelled { failed = true }
            }
        }
        .task {
            guard duration > 1 else { return }
            peaks = (try? await app.api.get("/api/share/track/\(track.id)/waveform",
                                            timeout: 18, as: [Double].self)) ?? []
        }
    }

    private var picker: some View {
        VStack {
            Text("\(formatTime(start)) – \(formatTime(min(duration, start + 30)))")
                .monospacedDigit().font(.headline)
            if !peaks.isEmpty {
                GeometryReader { geo in
                    Canvas { context, size in
                        let step = size.width / CGFloat(peaks.count)
                        for (i, peak) in peaks.enumerated() {
                            let time = Double(i) * duration / Double(peaks.count)
                            let selected = time < start + 30 && time + duration / Double(peaks.count) > start
                            let h = max(3, size.height * CGFloat(peak))
                            let bar = CGRect(x: CGFloat(i) * step, y: (size.height - h) / 2,
                                             width: step * 0.72, height: h)
                            context.fill(Path(bar), with: .color(selected ? Color.accentColor : .secondary.opacity(0.45)))
                        }
                    }
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                        let fraction = Double(value.location.x / max(1, geo.size.width))
                        start = min(lastStart, max(0, (duration * fraction).rounded()))
                    })
                }
                .frame(height: 60)
            }
            Slider(value: $start, in: 0...lastStart, step: 1) { Text("Начало фрагмента") }
            HStack {
                Button("С начала") { start = 0 }.frame(minHeight: 44)
                if player.current?.id == track.id {
                    Spacer()
                    Button("С текущего момента") {
                        start = min(lastStart, max(0, floor(player.clock.position)))
                    }
                    .frame(minHeight: 44)
                }
            }
        }
    }
}
