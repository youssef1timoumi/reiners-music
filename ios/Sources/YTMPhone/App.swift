import LinkCore
import SwiftUI

@main
struct YTMPhoneApp: App {
    @StateObject private var model = AppModel()
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(model)
                .environmentObject(model.store)
                .environmentObject(model.player)
                .environmentObject(model.youtube)
                .environmentObject(model.jam)
                .tint(.gold)
                .preferredColorScheme(.dark)
                .onChange(of: model.tab, initial: true) { Freezes.shared.at("\(model.tab)") }
                .onOpenURL { model.opened($0) }
                // Also in the background while music plays, for the computer's buttons.
                .task { await model.follow() }
                .onChange(of: phase, initial: true) {
                    Freezes.shared.watch(active: phase == .active)
                    model.far.active = phase == .active
                    if phase == .active { model.cameBack() }
                    if phase == .background { model.leaving() }
                }
        }
    }
}

enum Tab: Hashable { case home, library, search, downloads, settings }

struct RootView: View {
    @EnvironmentObject var model: AppModel
    @State private var showPlayer = false
    @State private var showJam = false
    /// The small player's height, for the pages under it.
    @State private var room: CGFloat = 0

    init() {
        let bar = UITabBarAppearance()
        bar.configureWithOpaqueBackground()
        bar.backgroundColor = UIColor(Color.page)
        bar.shadowColor = .clear
        for look in [bar.stackedLayoutAppearance, bar.inlineLayoutAppearance, bar.compactInlineLayoutAppearance] {
            look.normal.iconColor = UIColor(white: 0.62, alpha: 1)
            look.normal.titleTextAttributes = [.foregroundColor: UIColor(white: 0.62, alpha: 1), .font: UIFont.systemFont(ofSize: 10, weight: .medium)]
            look.selected.iconColor = .white
            look.selected.titleTextAttributes = [.foregroundColor: UIColor.white, .font: UIFont.systemFont(ofSize: 10, weight: .semibold)]
        }
        UITabBar.appearance().standardAppearance = bar
        UITabBar.appearance().scrollEdgeAppearance = bar
    }

    var body: some View {
        ZStack {
            HiddenBrowser()
            VolumeTaker(far: model.far)
            tabs
        }
        .sheet(isPresented: $showPlayer) { PlayerView() }
        .alert(model.offered?.isServer == true ? "Link with this server?" : model.link == nil ? "Link with this computer?" : "Add this computer?", isPresented: offering, presenting: model.offered) { link in
            Button("Link") { model.accept(link) }
            Button("Cancel", role: .cancel) {}
        } message: { link in
            Text(link.isServer
                 ? "Only link if someone you trust gave you this code for their Reiner's Music server (\(link.hosts.first ?? ""))."
                 : "Only link if you just scanned this code from Reiner's Music on your own computer (\(link.hosts.first ?? "")).")
        }
        .asksToJoin(model.jam) { showPlayer = false; showJam = true }
        .sheet(isPresented: $showJam) { JamView() }
        .problems(root: true)
        .addsToPlaylists(model, shown: !showPlayer)
        .asksHowToGet(model, shown: !showPlayer)
        .toasts()
        .task(id: model.added) {
            guard model.added != nil else { return }
            try? await Task.sleep(for: .seconds(2.5))
            if !Task.isCancelled { model.added = nil }
        }
    }

    private var tabs: some View {
        TabView(selection: $model.tab) {
            page(HomeView()).tabItem { Label("Home", systemImage: "house") }.tag(Tab.home)
            page(LibraryView()).tabItem { Label("Library", systemImage: "square.stack") }.tag(Tab.library)
            // In the middle, where a thumb finds it.
            page(SearchView()).tabItem { Label("Search", systemImage: "magnifyingglass") }.tag(Tab.search)
            page(DownloadsView()).tabItem { Label("Downloads", systemImage: "arrow.down.circle") }.tag(Tab.downloads)
            page(SettingsView()).tabItem { Label("Settings", systemImage: "gearshape") }.tag(Tab.settings)
        }
    }

    private var offering: Binding<Bool> {
        Binding(get: { model.offered != nil }, set: { if !$0 { model.offered = nil } })
    }

    private func page(_ content: some View) -> some View {
        NavigationStack { content.toolbarBackground(Color.page, for: .navigationBar) }
            .environment(\.playerRoom, model.current == nil ? 0 : room)
            .overlay(alignment: .bottom) {
                if model.current != nil {
                    MiniPlayer { showPlayer = true }
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { room = $0 }
                }
            }
    }
}
