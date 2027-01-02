import SwiftUI
import UIKit

@main
struct MusikApp: App {
    @StateObject private var app = AppState()

    init() {
        let tabs = UITabBarAppearance()
        tabs.configureWithOpaqueBackground()
        tabs.backgroundColor = UIColor(Theme.surface)
        tabs.shadowColor = .separator
        let normal = UIColor(Theme.muted)
        let selected = UIColor(Theme.accent)
        for item in [tabs.stackedLayoutAppearance, tabs.inlineLayoutAppearance, tabs.compactInlineLayoutAppearance] {
            item.normal.iconColor = normal
            item.normal.titleTextAttributes = [.foregroundColor: normal]
            item.selected.iconColor = selected
            item.selected.titleTextAttributes = [.foregroundColor: selected]
        }
        UITabBar.appearance().standardAppearance = tabs
        UITabBar.appearance().scrollEdgeAppearance = tabs

        let navigation = UINavigationBarAppearance()
        navigation.configureWithTransparentBackground()
        navigation.titleTextAttributes = [.foregroundColor: UIColor.label]
        navigation.largeTitleTextAttributes = [.foregroundColor: UIColor.label]
        UINavigationBar.appearance().standardAppearance = navigation
        UINavigationBar.appearance().scrollEdgeAppearance = navigation
        UINavigationBar.appearance().compactAppearance = navigation
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(app)
                .environmentObject(app.player)
                .environmentObject(app.player.clock)
                .environmentObject(app.offline)
                .tint(Theme.accent)
                .onOpenURL { app.open($0) }
        }
    }
}

struct RootView: View {
    @EnvironmentObject var app: AppState

    var body: some View {
        ZStack {
            Theme.backdrop
            switch app.phase {
            case .checking:
                VStack(spacing: 16) {
                    Text("musik").font(.display(44))
                    ProgressView()
                }
            case .login:
                LoginView()
            case .ready:
                MainView()
            }
        }
        .overlay(alignment: .top) { ToastView() }
        .task { await app.bootstrap() }
    }
}

struct MainView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @EnvironmentObject var app: AppState
    @EnvironmentObject var player: PlayerController
    @StateObject private var radioBackdrop = RadioBackdropPresentation()
    @State private var showPlayer = false
    @State private var openingCover: PlayerCoverPreview?
    @State private var playerPresentation = PlayerPresentation()
    @State private var reopenPlayer = false
    @Namespace private var playerZoom
    @State private var selection = 0
    @State private var miniPlayerTops: [Int: CGFloat] = [:]
    @State private var paths: [NavigationPath] = Array(repeating: NavigationPath(), count: 4)

    var body: some View {
        TabView(selection: $selection) {
            tab(0) {
                HomeView(animateRadio: selection == 0 && paths[0].isEmpty && !playerPresentation.sheetInFlight,
                         radioBackdrop: radioBackdrop)
            }
                .tabItem { Label("Главная", systemImage: "house.fill") }
                .tag(0)
            tab(1) { LibraryView(openDownloads: openDownloads) }
                .tabItem { Label("Библиотека", systemImage: "music.note.list") }
                .tag(1)
            tab(2) { DownloadsView { route in paths[2].append(route) } }
                .tabItem { Label("Сохранённые", systemImage: "arrow.down.circle.fill") }
                .tag(2)
            tab(3) { ProfileView() }
                .tabItem { Label("Профиль", systemImage: "person.crop.circle") }
                .tag(3)
        }
        .environment(\.openSavedTracks, openDownloads)
        .sheet(isPresented: $showPlayer, onDismiss: playerDidDismiss) {
            playerSheet
                .environmentObject(app)
                .environmentObject(player)
                .environmentObject(player.clock)
                .environmentObject(app.offline)
                .presentationDragIndicator(.hidden)
        }
        .background(TabReselectObserver())
        .onReceive(NotificationCenter.default.publisher(for: .tabReselected)) { note in
            // tapping the current tab: first back to its root, then (already there) to the top
            guard let i = note.object as? Int, i == selection, paths.indices.contains(i) else { return }
            if paths[i].isEmpty {
                NotificationCenter.default.post(name: .tabScrollToTop, object: i)
            } else {
                withAnimation(reduceMotion ? nil : .default) { paths[i] = NavigationPath() }
            }
        }
        .onAppear {
            if app.offlineLaunch { selection = 2 }
            openPendingLink()
        }
        .onChange(of: app.pendingLink) { _ in openPendingLink() }
        .onChange(of: app.pendingRoute) { route in
            guard let route else { return }
            app.pendingRoute = nil
            if let destination = playerPresentation.route(route, from: selection) {
                push(destination)
            } else {
                showPlayer = false
            }
        }
    }

    private var playerSheet: some View {
        NowPlayingView(openingCover: openingCover) { route in
            guard showPlayer else { return }
            // Start the destination's data and photo tasks while the sheet closes.
            push(.init(route: route, tab: selection))
            showPlayer = false
        }
        .musikPlayerZoom(tab: playerPresentation.sourceTab, namespace: playerZoom, destination: true)
    }

    private func openPlayer(sourceTab: Int?, preview: PlayerCoverPreview? = nil) {
        guard playerPresentation.begin(sourceTab: reduceMotion ? nil : sourceTab, originTab: selection) else {
            if !showPlayer { reopenPlayer = true }
            return
        }
        openingCover = preview
        showPlayer = true
    }

    private func playerDidDismiss() {
        openingCover = nil
        if let destination = playerPresentation.didDismiss() { push(destination) }
        if reopenPlayer {
            reopenPlayer = false
            openPlayer(sourceTab: nil)
        }
    }

    private func push(_ destination: PlayerPresentation.Destination) {
        guard paths.indices.contains(destination.tab) else { return }
        paths[destination.tab].append(destination.route)
    }

    private func openDownloads() {
        paths[2] = NavigationPath()
        selection = 2
    }

    /// A shared link: a track starts playing with the player open; an artist or an album
    /// is pushed onto the current tab.
    private func openPendingLink() {
        guard let link = app.pendingLink else { return }
        app.pendingLink = nil
        switch link {
        case .track(let id):
            player.play(["track_id": id])
            openPlayer(sourceTab: nil)
        case .route(let route):
            app.pendingRoute = route
        }
    }

    private func tab<Content: View>(_ index: Int, @ViewBuilder _ content: () -> Content) -> some View {
        NavigationStack(path: $paths[index]) {
            content()
                .withRoutes()
        }
        .environment(\.miniPlayerTop, player.current == nil ? nil : miniPlayerTops[index])
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if player.current != nil {
                MiniPlayer(active: selection == index && !playerPresentation.sheetInFlight,
                           sourceTab: selection == index && !reduceMotion ? index : nil,
                           zoomNamespace: playerZoom) { openPlayer(sourceTab: index, preview: $0) }
                    .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: {
                        miniPlayerTops[index] = $0
                    }
                    .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.25), value: player.current != nil)
    }
}
