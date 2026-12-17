import LinkCore
import SwiftUI

@main
struct YTMPhoneApp: App {
    @StateObject private var model = AppModel()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(model)
                .environmentObject(model.store)
                .environmentObject(model.player)
                .tint(.red)
                .preferredColorScheme(.dark)
                .onOpenURL { model.opened($0) }
                // Also in the background while music plays, for the computer's buttons.
                .task { await model.follow() }
        }
    }
}

struct RootView: View {
    @EnvironmentObject var model: AppModel
    @State private var showPlayer = false

    var body: some View {
        TabView {
            page(LibraryView()).tabItem { Label("Library", systemImage: "music.note.list") }
            page(SearchView()).tabItem { Label("Search", systemImage: "magnifyingglass") }
            page(DownloadsView()).tabItem { Label("Downloads", systemImage: "arrow.down.circle") }
            page(ComputerView()).tabItem { Label("Computer", systemImage: "desktopcomputer") }
        }
        .sheet(isPresented: $showPlayer) { PlayerView().problems(model, shown: showPlayer) }
        .alert(model.offered?.isServer == true ? "Link with this server?" : "Link with this computer?", isPresented: offering, presenting: model.offered) { link in
            Button("Link") { model.accept(link) }
            Button("Cancel", role: .cancel) {}
        } message: { link in
            Text(link.isServer
                 ? "Only link if someone you trust gave you this code for their Reiner's Music server (\(link.hosts.first ?? ""))."
                 : "Only link if you just scanned this code from Reiner's Music on your own computer (\(link.hosts.first ?? "")).")
        }
        .problems(model, shown: !showPlayer)
    }

    private var offering: Binding<Bool> {
        Binding(get: { model.offered != nil }, set: { if !$0 { model.offered = nil } })
    }

    private func page(_ content: some View) -> some View {
        NavigationStack { content }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if model.current != nil { MiniPlayer { showPlayer = true } }
            }
    }
}

extension View {
    /// What went wrong, on whichever screen is in front.
    func problems(_ model: AppModel, shown: Bool) -> some View {
        alert("Something went wrong", isPresented: Binding(get: { shown && model.error != nil }, set: { if !$0 { model.error = nil } })) {
            Button("OK") {}
        } message: {
            Text(model.error ?? "")
        }
    }
}
