import SwiftUI

struct MiniPlayer: View {
    @EnvironmentObject var player: PlayerController
    let open: () -> Void

    /// 44 pt artwork + 2 × 8 pt padding + 2 pt progress line.
    static let height: CGFloat = 76

    var body: some View {
        if let track = player.current {
            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    Button(action: open) {
                        HStack(spacing: 12) {
                            ArtworkView(trackId: track.id, size: 96, fallback: track.displayTitle, cornerRadius: 8)
                                .frame(width: 44, height: 44)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(track.displayTitle).font(.subheadline.weight(.semibold)).lineLimit(1)
                                Text(track.displayArtist).font(.caption).foregroundStyle(Theme.muted).lineLimit(1)
                            }
                            Spacer(minLength: 4)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("Открывает плеер")
                    .modifier(PlayerSwipe(threshold: 60, onTap: open))
                    Button {
                        Haptics.press()
                        player.togglePlay()
                    } label: {
                        Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                            .font(.title3)
                            .frame(width: 40, height: 40)
                    }
                    Button {
                        Haptics.tap()
                        player.skip()
                    } label: {
                        Image(systemName: "forward.fill")
                            .font(.title3)
                            .frame(width: 40, height: 40)
                    }
                    .disabled(player.busy)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                MiniProgress()
            }
            .foregroundStyle(.primary)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            .background(Theme.surface.opacity(0.72), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous)
                .stroke(Color.white.opacity(0.1)))
            .shadow(color: .black.opacity(0.38), radius: 18, y: 8)
            .padding(.horizontal, 12)
            .padding(.bottom, 6)
        }
    }
}

/// The thin progress line: the only part of the mini player that redraws every tick.
private struct MiniProgress: View {
    @EnvironmentObject var clock: PlaybackClock

    var body: some View {
        GeometryReader { geo in
            Rectangle()
                .fill(Theme.accent)
                .frame(width: geo.size.width * progress)
        }
        .frame(height: 2)
    }

    private var progress: CGFloat {
        guard clock.duration > 0 else { return 0 }
        return CGFloat(min(1, max(0, clock.position / clock.duration)))
    }
}
