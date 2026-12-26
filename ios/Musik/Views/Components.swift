import SwiftUI
import UIKit

// MARK: - Navigation

enum Route: Hashable {
    case artist(String)
    case album(artist: String?, album: String)
    case search
    case savedSearch
    case profile(ProfileSection)
    case replacement(Int)
}

extension View {
    func withRoutes() -> some View {
        navigationDestination(for: Route.self) { route in
            switch route {
            case .artist(let name): ArtistDetailView(artist: name)
            case .album(let artist, let album): AlbumDetailView(artist: artist, album: album)
            case .search: SearchView()
            case .savedSearch: SearchView(savedOnly: true)
            case .profile(let section): ProfileSectionView(section: section)
            case .replacement(let id): TrackReplacementReview(trackID: id)
            }
        }
    }

}

// MARK: - Shelves

struct Shelf<Content: View>: View {
    let title: String
    var subtitle: String?
    /// A control at the right end of the title row (e.g. «Обновить» on the mixes).
    var trailing: AnyView?
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.title3.weight(.bold))
                    if let subtitle {
                        Text(subtitle).font(.footnote).foregroundStyle(Theme.muted)
                    }
                }
                Spacer(minLength: 8)
                if let trailing { trailing }
            }
            .padding(.horizontal, 16)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 14) {
                    content()
                }
                .padding(.horizontal, 16)
            }
        }
    }
}

struct MixCard: View {
    let mix: Mix
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                ZStack(alignment: .bottomLeading) {
                    if let cover = mix.coverTrackId {
                        ArtworkView(trackId: cover, size: 256, fallback: mix.title, cornerRadius: 14)
                    } else {
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(LinearGradient(colors: Theme.placeholder(for: mix.kind.count),
                                                 startPoint: .topLeading, endPoint: .bottomTrailing))
                            .aspectRatio(1, contentMode: .fit)
                    }
                    if mix.today == true {
                        Text("сегодня")
                            .font(.caption2.weight(.bold))
                            .padding(.horizontal, 8).padding(.vertical, 4)
                            .background(Theme.accent, in: Capsule())
                            .foregroundStyle(Theme.onAccent)
                            .padding(8)
                    }
                }
                .frame(width: 150, height: 150)
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .stroke(mix.highlight == true ? Theme.accent.opacity(0.7) : .clear, lineWidth: 2)
                )
                Text(mix.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                Text(mix.metaLabel).font(.caption).foregroundStyle(Theme.muted).lineLimit(1)
            }
            .frame(width: 150, alignment: .leading)
            .opacity(mix.ready == false ? 0.55 : 1)
        }
        .buttonStyle(.plain)
    }
}

struct TrackCard: View {
    let track: Track
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                ArtworkView(trackId: track.id, size: 256, fallback: track.displayTitle, cornerRadius: 12)
                    .frame(width: 132, height: 132)
                Text(track.displayTitle).font(.subheadline.weight(.semibold)).lineLimit(1)
                Text(track.displayArtist).font(.caption).foregroundStyle(Theme.muted).lineLimit(1)
            }
            .frame(width: 132, alignment: .leading)
        }
        .buttonStyle(.plain)
    }
}

struct ArtistCard: View {
    let artist: ArtistItem

    var body: some View {
        NavigationLink(value: Route.artist(artist.artist)) {
            VStack(spacing: 6) {
                ArtistAvatar(artist: artist.artist, coverTrackId: artist.coverTrackId, size: 256, cornerRadius: 60)
                    .frame(width: 112, height: 112)
                Text(artist.artist).font(.subheadline.weight(.semibold)).lineLimit(1)
                if let n = artist.tracks {
                    Text("\(n) \(tracksWord(n))").font(.caption).foregroundStyle(Theme.muted)
                }
            }
            .frame(width: 116)
        }
        .buttonStyle(.plain)
    }
}

struct AlbumCard: View {
    let album: AlbumItem

    var body: some View {
        NavigationLink(value: Route.album(artist: album.artist, album: album.album)) {
            VStack(alignment: .leading, spacing: 6) {
                ArtworkView(trackId: album.coverTrackId, size: 256, fallback: album.album, cornerRadius: 12)
                    .frame(width: 140, height: 140)
                Text(album.album).font(.subheadline.weight(.semibold)).lineLimit(1)
                Text(album.artist ?? "").font(.caption).foregroundStyle(Theme.muted).lineLimit(1)
            }
            .frame(width: 140, alignment: .leading)
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Rows

/// An artist in a vertical list: avatar, name, track count, a heart when favourite.
struct ArtistListRow: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @EnvironmentObject var app: AppState
    let artist: ArtistItem

    var body: some View {
        NavigationLink(value: Route.artist(artist.artist)) {
            HStack(spacing: 12) {
                ArtistAvatar(artist: artist.artist, coverTrackId: artist.coverTrackId, size: 96, cornerRadius: 22)
                    .frame(width: 44, height: 44)
                VStack(alignment: .leading) {
                    Text(artist.artist).lineLimit(typeSize >= .xxLarge ? 2 : 1)
                    Text("\(artist.tracks ?? 0) \(tracksWord(artist.tracks ?? 0))").font(.caption).foregroundStyle(Theme.muted)
                }
                Spacer()
                if app.favoriteArtists.contains(artist.artist) {
                    Image(systemName: "heart.fill").font(.caption).foregroundStyle(Theme.accent)
                }
            }
        }
        .padding(.vertical, 5)
        .listRowBackground(Color.clear)
    }
}

/// An album in a vertical list: cover, title, artist · track count, a heart when favourite.
struct AlbumListRow: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @EnvironmentObject var app: AppState
    let album: AlbumItem

    var body: some View {
        NavigationLink(value: Route.album(artist: album.artist, album: album.album)) {
            HStack(spacing: 12) {
                ArtworkView(trackId: album.coverTrackId, size: 96, fallback: album.album, cornerRadius: 6)
                    .frame(width: 44, height: 44)
                VStack(alignment: .leading) {
                    Text(album.album).lineLimit(typeSize >= .xxLarge ? 2 : 1)
                    Text([album.artist ?? "", "\(album.tracks ?? 0) \(tracksWord(album.tracks ?? 0))", album.game == true ? "OST" : ""]
                        .filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(.caption).foregroundStyle(Theme.muted).lineLimit(typeSize >= .xxLarge ? 2 : 1)
                }
                Spacer()
                if app.isFavorite(album: album) {
                    Image(systemName: "heart.fill").font(.caption).foregroundStyle(Theme.accent)
                }
            }
        }
        .padding(.vertical, 5)
        .listRowBackground(Color.clear)
    }
}

struct TrackRow: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var sharing: Track?
    @ObservedObject private var photos = ArtistPhotos.shared
    @EnvironmentObject var app: AppState
    @EnvironmentObject var player: PlayerController
    @EnvironmentObject var offline: OfflineStore
    let track: Track
    static func durationLabel(_ seconds: Double?) -> String {
        guard let seconds, seconds.isFinite, seconds > 0, seconds < Double(Int.max) else { return "—" }
        return formatTime(seconds)
    }

    var unheard = false
    var reason: String?
    var showsFavoriteAtTrailingEdge = false
    let action: () -> Void

    var body: some View {
        let isFavorite = app.favoriteTracks.contains(track.id)
        HStack(spacing: 0) {
            Button(action: action) {
                HStack(spacing: 13) {
                    ArtworkView(trackId: track.id, size: 256, fallback: track.displayTitle, cornerRadius: 10,
                                alternate: photos.url(for: track.artist, width: 256, api: app.api))
                        .frame(width: 56, height: 56)
                        .overlay(alignment: .bottomTrailing) {
                            if offline.downloading.contains(track.id) {
                                ProgressView().controlSize(.small).padding(4).background(.black.opacity(0.7), in: Circle())
                            } else if offline.isSaved(track.id) {
                                Image(systemName: "arrow.down.circle.fill").font(.caption)
                                    .foregroundStyle(.white, .black.opacity(0.75)).padding(3)
                            }
                        }
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(track.displayTitle).font(.body.weight(.semibold))
                                .foregroundStyle(isCurrent ? Theme.accentBright : Theme.cream)
                            if unheard && !isCurrent {
                                Circle().fill(Theme.accent).frame(width: 6, height: 6)
                                    .accessibilityLabel("Ещё не звучал")
                            }
                            if isFavorite && !showsFavoriteAtTrailingEdge {
                                favoriteIndicator
                            }
                        }
                        Text([track.artist.nonEmpty ?? track.album, reason].compactMap { $0 }.joined(separator: " · "))
                            .font(.subheadline).foregroundStyle(Theme.muted)
                    }
                    .lineLimit(typeSize >= .xxLarge ? 2 : 1)
                    Spacer(minLength: 0)
                    Text(Self.durationLabel(track.duration)).font(.subheadline.monospacedDigit())
                        .foregroundStyle(Theme.muted).fixedSize()
                    if isFavorite && showsFavoriteAtTrailingEdge {
                        favoriteIndicator
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Menu {
                TrackMenu(track: track, sharing: $sharing)
            } label: {
                Image(systemName: "ellipsis").font(.body.bold()).foregroundStyle(Theme.cream)
                    .frame(width: 44, height: 48).contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Действия с треком «\(track.displayTitle)»")
        }
        .padding(.vertical, 3)
        .listRowSeparator(.hidden)
        .contextMenu { TrackMenu(track: track, sharing: $sharing) }
        .sheet(item: $sharing) { TrackShareView(track: $0) }
    }

    private var favoriteIndicator: some View {
        Image(systemName: "heart.fill")
            .font(.caption2)
            .foregroundStyle(Theme.love)
            .accessibilityLabel("В любимых")
    }

    private var isCurrent: Bool { player.current?.id == track.id }
}

struct TrackMenu: View {
    @EnvironmentObject var app: AppState
    @EnvironmentObject var player: PlayerController
    @EnvironmentObject var offline: OfflineStore
    let track: Track
    @Binding var sharing: Track?

    var body: some View {
        Text(track.displayTitle)
        if offline.isSaved(track.id) {
            Button(role: .destructive) {
                offline.remove(track.id)
            } label: { Label("Удалить с телефона", systemImage: "trash") }
        } else {
            Button {
                offline.save(track)
            } label: { Label("Сохранить на телефон", systemImage: "arrow.down.circle") }
        }
        Button {
            player.play(["track_id": track.id, "name": track.displayTitle])
        } label: { Label("Играть трек", systemImage: "play.fill") }
        Button { sharing = track } label: { Label("Поделиться", systemImage: "square.and.arrow.up") }
        Button {
            player.startRadio(seed: track.id)
        } label: { Label("Радио от трека", systemImage: "dot.radiowaves.left.and.right") }
        Button {
            Task { await app.addLater(track.id) }
        } label: { Label("Потом", systemImage: "clock") }
        Button {
            Task { await app.toggleFavoriteTrack(track.id, track: track) }
        } label: {
            app.favoriteTracks.contains(track.id)
                ? Label("Убрать из любимых", systemImage: "heart.slash")
                : Label("В любимые", systemImage: "heart")
        }
        if let artist = track.artist.nonEmpty {
            Button {
                player.playCatalog(artist: artist)
            } label: { Label("Весь артист", systemImage: "music.mic") }
        }
        Menu {
            Button(role: .destructive) {
                player.hide(.track, track: track)
            } label: { Label("Скрыть этот трек", systemImage: "eye.slash") }
            if let artist = track.artist.nonEmpty {
                Button(role: .destructive) {
                    player.hide(.artist, track: track)
                } label: { Label("Скрыть артиста «\(artist)»", systemImage: "person.crop.circle.badge.xmark") }
            }
        } label: { Label("Не предлагать", systemImage: "eye.slash") }
        if let album = track.album.nonEmpty {
            Button {
                player.playCatalog(artist: track.artist, album: album)
            } label: { Label("Весь альбом", systemImage: "square.stack") }
        }
    }
}

/// Download state of a track: tap to save, a spinner while downloading, a filled
/// icon once it is on the phone (tap again to remove).
struct SaveButton: View {
    @EnvironmentObject var offline: OfflineStore
    let track: Track
    var font: Font = .body

    var body: some View {
        Button {
            if offline.isSaved(track.id) {
                offline.remove(track.id)
                AppToast.show("Удалено с телефона")
            } else {
                offline.save(track)
            }
        } label: {
            Group {
                if offline.downloading.contains(track.id) {
                    ProgressView().controlSize(.small)
                } else if offline.isSaved(track.id) {
                    Image(systemName: "arrow.down.circle.fill").foregroundStyle(Theme.accent)
                } else {
                    Image(systemName: "arrow.down.circle").foregroundStyle(Theme.muted)
                }
            }
            .font(font)
            .frame(width: 30, height: 30)
            .tapTarget()
        }
        .buttonStyle(.plain)
        .accessibilityLabel(offline.isSaved(track.id) ? "Удалить с телефона" : "Сохранить")
    }
}

// MARK: - Misc

struct ToastView: View {
    @EnvironmentObject var app: AppState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if let message = app.toast {
                Text(message)
                    .font(.subheadline.weight(.semibold))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .background(.ultraThinMaterial, in: Capsule())
                    .overlay(Capsule().stroke(Theme.accent.opacity(0.35)))
                    .padding(.top, 8)
                    .padding(.horizontal, 24)
                    .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
                    .onTapGesture { app.toast = nil }
            }
        }
        .animation(reduceMotion ? .easeOut(duration: 0.15) : .spring(response: 0.3, dampingFraction: 0.91),
                   value: app.toast)
    }
}

struct EmptyHint: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(Theme.muted)
            .padding(.horizontal, 16)
    }
}

struct ShareItem: Identifiable {
    let url: URL
    var id: String { url.absoluteString }
}

struct ActivityView: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
