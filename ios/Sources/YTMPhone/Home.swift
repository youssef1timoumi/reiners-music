import LinkCore
import SwiftUI

/// YouTube Music's Home: Mixed for you, New releases, Quick picks and the rest, each a row to
/// swipe. From the computer, or asked by this iPhone itself, as you when you're signed in.
struct HomeView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var store: SongStore
    @EnvironmentObject var youtube: YouTubeAccount
    @State private var home: Home?
    @State private var failed: String?
    @State private var kind = Kind.all

    enum Kind: String, CaseIterable { case all = "All", songs = "Songs", playlists = "Playlists", albums = "Albums" }

    /// What the chip picked lets through.
    private var shelves: [HomeShelf] {
        (home?.shelves ?? []).compactMap { shelf in
            var shelf = shelf
            switch kind {
            case .all: break
            case .songs: shelf.lists = []
            case .playlists, .albums:
                shelf.songs = []
                shelf.lists = shelf.lists.filter { ($0.kind == "album") == (kind == .albums) }
            }
            return shelf.lists.isEmpty && shelf.songs.isEmpty ? nil : shelf
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 30) {
                if kind == .all { shortcuts }
                if !youtube.signedIn, !model.connected { YouTubeCard().padding(.horizontal, 16) }
                if home != nil {
                    ForEach(shelves) { shelf in
                        if !shelf.lists.isEmpty { lists(shelf) } else { songs(shelf) }
                    }
                    if shelves.isEmpty {
                        Text(kind == .all ? "Nothing on Home yet. Play some music, and YouTube Music fills it in." : "Nothing here right now.")
                            .font(.footnote).foregroundStyle(.secondary).padding(.horizontal, 16)
                    }
                } else if let failed {
                    VStack(alignment: .leading, spacing: 12) {
                        Text(failed).font(.footnote).foregroundStyle(.secondary)
                        Button("Try again") { self.failed = nil; Task { await load() } }.font(.subheadline.weight(.semibold))
                    }
                    .padding(.horizontal, 16)
                } else {
                    ForEach(0 ..< 3, id: \.self) { _ in LoadingShelf() }
                }
            }
            .padding(.top, 12)
        }
        .refreshable { await load() }
        .clearOfPlayer()
        .safeAreaInset(edge: .top, spacing: 0) {
            VStack(spacing: 10) {
                PageHeader(title: greeting)
                Chips(all: Kind.allCases, picked: $kind)
            }
            .padding(.bottom, 10)
            .pageBackground()
        }
        .pageBackground()
        .toolbar(.hidden, for: .navigationBar)
        .navigationTitle("Home")
        .task(id: youtube.signedIn) {
            if home == nil { home = store.remembered("home") }
            await load()
        }
        .onChange(of: model.computers.current?.id) { Task { await load() } }
        // The computer's back, or gone.
        .onChange(of: model.connected) { if model.connected || home == nil { Task { await load() } } }
        .onChange(of: model.net) { if model.net { Task { await load() } } }
    }

    private var greeting: String {
        switch Calendar.current.component(.hour, from: Date()) {
        case 5 ..< 12: "Good morning"
        case 12 ..< 18: "Good afternoon"
        default: "Good evening"
        }
    }

    private func title(_ text: String) -> some View {
        Text(text).font(.title3.bold()).lineLimit(1).padding(.horizontal, 16).accessibilityAddTraits(.isHeader)
    }

    /// The quick way back to what's played most, two by two.
    private var shortcuts: some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
            NavigationLink { ListPage(card: .liked) } label: {
                Shortcut(title: "Liked music") { LikedArt() }
            }
            Button { model.tab = .downloads } label: {
                Shortcut(title: "Downloads") {
                    Color.gold.overlay(Image(systemName: "arrow.down").font(.title3.weight(.bold)).foregroundStyle(.black))
                }
            }
            ForEach(store.lists.filter { $0.id != "LM" }.prefix(4)) { list in
                NavigationLink { ListPage(card: list.card) } label: {
                    Shortcut(title: list.card.title) { Cover(url: list.card.cover, corner: 0) }
                }
            }
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 16)
    }

    /// Albums and playlists, big covers in a row.
    private func lists(_ shelf: HomeShelf) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            title(shelf.title)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 14) {
                    ForEach(shelf.lists) { card in
                        NavigationLink { ListPage(card: card) } label: { ListTile(card: card).frame(width: 148) }
                            .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 16)
            }
        }
    }

    /// Songs four to a column, the columns side by side, as Quick picks are.
    private func songs(_ shelf: HomeShelf) -> some View {
        let rows = Array(repeating: GridItem(.fixed(56), spacing: 4), count: min(4, shelf.songs.count))
        return VStack(alignment: .leading, spacing: 10) {
            title(shelf.title)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHGrid(rows: rows, spacing: 14) {
                    ForEach(Array(shelf.songs.enumerated()), id: \.offset) { i, song in
                        SongRow(song: song) { model.play(shelf.songs, at: i) }
                            .frame(width: 310, alignment: .leading)
                    }
                }
                .scrollTargetLayout()
                .padding(.horizontal, 16)
            }
            .scrollTargetBehavior(.viewAligned)
        }
    }

    private func load() async {
        do {
            let new = try await model.fetch { try await $0.home() }
            home = new
            failed = nil
            store.remember(new, as: "home")
        } catch is CancellationError {
            return
        } catch {
            if home == nil { failed = error.localizedDescription }
        }
    }
}

/// A quick-access tile: a picture on the left, the name beside it.
struct Shortcut<Picture: View>: View {
    let title: String
    @ViewBuilder var picture: Picture

    var body: some View {
        HStack(spacing: 10) {
            picture.frame(width: 54, height: 54).clipped()
            Text(title).font(.caption.weight(.bold)).lineLimit(2).multilineTextAlignment(.leading)
            Spacer(minLength: 4)
        }
        .frame(height: 54)
        .background(Color.card)
        .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
        .contentShape(Rectangle())
    }
}

/// A playlist's or album's songs.
struct ListPage: View {
    let card: ListCard

    var body: some View {
        FetchedSongs(title: card.title, key: "\(card.kind)-\(card.id)", cover: card.cover, subtitle: card.subtitle, card: card) { [card] in
            try await $0.list(card)
        }
    }
}

extension ListCard {
    static let liked = ListCard(kind: "playlist", id: "LM", title: "Liked music", subtitle: "")
}

/// How to have your own Home and library here: signing in to YouTube Music.
struct YouTubeCard: View {
    @State private var signingIn = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 5) {
                Text("Make this yours").font(.headline)
                Text("Sign in to YouTube Music to see your own Home, playlists and liked songs, with your computer off.")
                    .font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Button { signingIn = true } label: {
                Text("Sign in to YouTube Music").font(.subheadline.weight(.bold)).frame(maxWidth: .infinity).frame(height: 44)
            }
            .buttonStyle(Solid(fill: .white, ink: .black))
            Text("You sign in on Google's own page. This app doesn't read your password, and the sign-in stays on this iPhone.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.card))
        .sheet(isPresented: $signingIn) { YouTubeSignIn() }
    }
}
