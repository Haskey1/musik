import SwiftUI
import UIKit

struct ArtistPullRefresh {
    enum Position: Equatable {
        case resting, moving, extended

        init(_ pull: CGFloat) {
            if pull >= 90 { self = .extended }
            else if pull <= 1 { self = .resting }
            else { self = .moving }
        }
    }

    private var armed = false

    mutating func update(_ position: Position) -> Bool {
        if position == .extended { armed = true }
        guard armed, position == .resting else { return false }
        armed = false
        return true
    }
}

/// Artist page header in the Yandex Music manner: the artist's photo across the whole
/// width, under the status bar, melting into the page colour taken from the photo.
/// Pulling the page down stretches the photo; scrolling up slides it away a little
/// slower than the page, and the name fades out as it reaches the navigation bar.
struct ArtistHero: View {
    let artist: String
    let photo: URL
    let subtitle: String
    let isFavorite: Bool
    let onPlay: () -> Void
    let onRadio: (() -> Void)?
    let onFavorite: () -> Void
    let onRefresh: () -> Void
    let photoHeight: CGFloat
    /// Page colour picked from the photo; the page under the header is painted with it.
    @Binding var tint: Color
    /// True once the name has scrolled under the navigation bar.
    @Binding var collapsed: Bool

    static let coordinateSpace = "artistScroll"

    @State private var image: UIImage?
    @State private var restY: CGFloat?
    @State private var refresh = ArtistPullRefresh()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 18) {
            GeometryReader { geo in
                let y = geo.frame(in: .named(Self.coordinateSpace)).minY
                let rest = restY ?? y
                let shift = y - rest              // > 0 pulled down, < 0 scrolled up
                let pull = max(0, shift)
                let base = photoHeight + max(0, rest)
                let stretch = reduceMotion ? 1 : 1 + pull / base
                let parallax = reduceMotion ? 0 : max(0, -shift) * 0.45
                // Keep the image layout fixed while the scroll view bounces.
                // The tint fills the space below the pinned image with Reduce Motion.
                ZStack(alignment: .bottom) {
                    picture
                        .frame(width: geo.size.width, height: base)
                        .clipped()
                        .overlay(fade)
                        .scaleEffect(stretch, anchor: .top)
                        .offset(y: parallax)
                        .frame(width: geo.size.width, height: base + pull, alignment: .top)
                        .background(tint)
                        .clipped()
                        .frame(height: photoHeight, alignment: .bottom)
                        .allowsHitTesting(false)

                    VStack(spacing: 6) {
                        Text(artist)
                            .musikDisplay(40)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                            .shadow(color: Theme.glass.opacity(0.35), radius: 8, y: 2)
                        Text(subtitle)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(Theme.playerLabel.opacity(0.85))
                    }
                    .foregroundStyle(Theme.playerLabel)
                    .padding(.horizontal, 20)
                    .padding(.bottom, 4)
                    .opacity(reduceMotion ? 1 : nameOpacity(shift))
                }
                .onAppear { if restY == nil { restY = y } }
                .onChange(of: ArtistPullRefresh.Position(pull)) { _, position in
                    if refresh.update(position) { onRefresh() }
                }
                .onChange(of: shift < -(photoHeight - 140)) { _, isCollapsed in
                    collapsed = isCollapsed
                }
            }
            .frame(height: photoHeight)

            MoodLayout(spacing: 10, centered: true) {
                Button(action: onPlay) { Label("Играть", systemImage: "play.fill") }
                    .buttonStyle(PrimaryButtonStyle())
                if let onRadio {
                    Button(action: onRadio) { Label("Радио", systemImage: "dot.radiowaves.left.and.right") }
                        .buttonStyle(GlassChipStyle())
                }
                Button(action: onFavorite) {
                    Image(systemName: isFavorite ? "heart.fill" : "heart")
                }
                .buttonStyle(GlassChipStyle(active: isFavorite))
            }
            .padding(.horizontal, 16)
        }
        .task(id: photo) { await load() }
    }

    @ViewBuilder
    private var picture: some View {
        ZStack {
            tint
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .transition(.opacity)
            }
        }
    }

    /// Shade the top for the status bar and the back button, clear over the
    /// face, then into the page colour.
    private var fade: some View {
        LinearGradient(stops: [
            .init(color: Theme.glass.opacity(0.62), location: 0),
            .init(color: .clear, location: 0.2),
            .init(color: .clear, location: 0.45),
            .init(color: tint.opacity(0.55), location: 0.72),
            .init(color: tint, location: 1),
        ], startPoint: .top, endPoint: .bottom)
    }

    private func nameOpacity(_ shift: CGFloat) -> Double {
        guard shift < 0 else { return 1 }
        return Double(max(0, 1 + shift / (photoHeight * 0.55)))
    }

    private func load() async {
        let result = await ImageLoader.shared.result(for: photo)
        guard !Task.isCancelled, let image = result.image else { return }
        withAnimation(reduceMotion || result.cached ? nil : .easeOut(duration: 0.35)) { self.image = image }
        let picked = await Task.detached(priority: .utility) { CoverColor.dominant(in: image) }.value
        if let picked, !Task.isCancelled {
            let dark = picked.withBrightness(factor: 0.72)
            var hue: CGFloat = 0, saturation: CGFloat = 0
            picked.getHue(&hue, saturation: &saturation, brightness: nil, alpha: nil)
            let light = UIColor(hue: hue, saturation: saturation * 0.14, brightness: 0.97, alpha: 1)
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.5)) {
                tint = Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? dark : light })
            }
        }
    }
}
