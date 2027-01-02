import SwiftUI

private struct MiniPlayerTopKey: EnvironmentKey {
    static let defaultValue: CGFloat? = nil
}

extension EnvironmentValues {
    var miniPlayerTop: CGFloat? {
        get { self[MiniPlayerTopKey.self] }
        set { self[MiniPlayerTopKey.self] = newValue }
    }
}

enum MiniPlayerLayout {
    // Pushed scroll views can inherit only the tab bar inset. Both edges are
    // in the same window, so a fully propagated safe area adds no extra space.
    static func overlap(viewportBottom: CGFloat, playerTop: CGFloat?) -> CGFloat {
        guard let playerTop else { return 0 }
        return max(0, viewportBottom - playerTop)
    }
}

struct MiniPlayer: View {
    @EnvironmentObject var player: PlayerController
    var active = true
    var sourceTab: Int? = nil
    var zoomNamespace: Namespace.ID? = nil
    let open: (PlayerCoverPreview?) -> Void
    private struct CoverSource: Identifiable {
        let id = UUID()
        let image: UIImage
        let key: ArtworkView.LoadKey
    }
    @State private var source: CoverSource?
    @State private var preview: PlayerCoverPreview?

    private func expand() {
        open(preview?.key.trackId == player.current?.id ? preview : nil)
    }

    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if let track = player.current {
            VStack(spacing: 0) {
                let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 2)) : AnyLayout(HStackLayout(spacing: 0))
                layout {
                    Button(action: expand) {
                        HStack(spacing: 12) {
                            ArtworkView(trackId: track.id, size: 96, fallback: track.displayTitle, cornerRadius: 8,
                                        onLoaded: { image, key in
                                source = CoverSource(image: image, key: key)
                            })
                                .frame(width: 44, height: 44)
                                .task(id: active ? source?.id : nil) {
                                    guard active, let source, source.key.trackId == track.id,
                                          !Task.isCancelled else { return }
                                    let prepared = await PlayerCoverPreview.prepare(key: source.key, image: source.image)
                                    guard !Task.isCancelled, player.current?.id == track.id else { return }
                                    preview = prepared
                                }
                                .musikPlayerZoom(tab: sourceTab, namespace: zoomNamespace)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(track.displayTitle).font(.subheadline.weight(.semibold)).lineLimit(typeSize >= .xxLarge ? 2 : 1)
                                Text(track.displayArtist).font(.caption).foregroundStyle(Theme.muted).lineLimit(typeSize >= .xxLarge ? 2 : 1)
                            }
                            .fixedSize(horizontal: false, vertical: true)
                            .id(track.id)
                            .transition(.opacity)
                            .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: track.id)
                            Spacer(minLength: 4)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, typeSize.isAccessibilitySize ? 0 : 8)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel([track.displayTitle, track.displayArtist].filter { !$0.isEmpty }.joined(separator: ", "))
                    .accessibilityHint("Открывает плеер")
                    .accessibilityIdentifier("mini-player-open")
                    .modifier(PlayerSwipe(threshold: 60, onTap: expand))
                    HStack(spacing: 12) {
                        Button {
                            player.userTogglePlayback()
                        } label: {
                            Image(systemName: player.showsPause ? "pause.fill" : "play.fill")
                                .contentTransition(.symbolEffect(.replace))
                                .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: player.showsPause)
                                .font(.title3)
                                .frame(width: 40, height: 40)
                                .tapTarget()
                        }
                        Button {
                            player.userNavigate(previous: false)
                        } label: {
                            Image(systemName: "forward.fill")
                                .font(.title3)
                                .frame(width: 40, height: 40)
                                .tapTarget()
                        }
                        .disabled(player.busy)
                    }
                    .padding(.trailing, typeSize.isAccessibilitySize ? 0 : 12)
                }
                .padding(.vertical, typeSize.isAccessibilitySize ? 8 : 0)
                MiniProgress(active: active)
            }
            .foregroundStyle(.primary)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            .background(Theme.surface.opacity(0.72), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous)
                .stroke(Color.white.opacity(0.1)).allowsHitTesting(false))
            .shadow(color: .black.opacity(0.38), radius: 18, y: 8)
            .padding(.horizontal, 12)
            .padding(.bottom, 6)
        }
    }
}

/// The thin progress line: the only part of the mini player that redraws every tick.
private struct MiniProgress: View {
    @EnvironmentObject var clock: PlaybackClock
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let active: Bool

    var body: some View {
        let moves = PlayerMotionActivity.canTick(visible: active, foreground: phase == .active,
                                                 paused: reduceMotion || !clock.isAdvancing)
        TimelineView(.animation(minimumInterval: 1.0 / 60, paused: !moves)) { _ in
            GeometryReader { geo in
                let position = clock.displayPosition(interpolate: moves)
                let fraction = clock.duration > 0 ? position / clock.duration : 0
                Rectangle().fill(Theme.accent).frame(width: geo.size.width * CGFloat(fraction))
            }
        }
        .frame(height: 2)
    }
}
