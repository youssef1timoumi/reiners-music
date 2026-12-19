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
                .tint(.red)
                .preferredColorScheme(.dark)
                .onOpenURL { model.opened($0) }
                // Also in the background while music plays, for the computer's buttons.
                .task { await model.follow() }
                .onChange(of: phase) { if phase == .active { model.cameBack() } }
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
            page(ComputerView()).tabItem { Label("Devices", systemImage: "laptopcomputer.and.iphone") }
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
        .addsToPlaylists(model, shown: !showPlayer)
        // What was just put in the queue, for a moment.
        .overlay(alignment: .top) {
            if let text = model.added {
                Label(text, systemImage: "text.badge.checkmark")
                    .font(.footnote.weight(.semibold))
                    .lineLimit(1)
                    .padding(.horizontal, 14).padding(.vertical, 9)
                    .background(.ultraThinMaterial, in: Capsule())
                    .padding(.top, 6)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .accessibilityAddTraits(.isStaticText)
            }
        }
        .animation(.spring(duration: 0.3), value: model.added)
        .task(id: model.added) {
            guard model.added != nil else { return }
            try? await Task.sleep(for: .seconds(2))
            model.added = nil
        }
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
