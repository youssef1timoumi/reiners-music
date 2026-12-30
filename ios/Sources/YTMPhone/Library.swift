import LinkCore
import SwiftUI

/// Your playlists and albums: from the computer, or YouTube Music with your sign-in here.
struct LibraryView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var store: SongStore
    @EnvironmentObject var youtube: YouTubeAccount
    @State private var library: Library?
    @State private var onPC: [OfflineList]?
    @State private var failed: String?
    @State private var kind = Kind.playlists
    @AppStorage("library as grid") private var grid = false
    @State private var naming = false
    @State private var renaming: ListCard?
    @State private var deleting: ListCard?
    @State private var searching = false
    @State private var filter = ""
    @FocusState private var typing: Bool
    /// Every song in your playlists and albums seen on this phone, for the search.
    @State private var known: [Song] = []

    enum Kind: String, CaseIterable { case playlists = "Playlists", albums = "Albums", downloaded = "Downloaded", onPC = "On your computer" }

    private var kinds: [Kind] { model.link == nil ? [.playlists, .albums, .downloaded] : Kind.allCases }

    var body: some View {
        ScrollView {
            Group {
                if !asked.isEmpty { results } else { page }
            }
            .padding(.top, 6)
        }
        .scrollDismissesKeyboard(.immediately)
        .refreshable { await load() }
        .clearOfPlayer()
        .safeAreaInset(edge: .top, spacing: 0) {
            VStack(spacing: 10) {
                PageHeader(title: "Your Library") {
                    Button { withAnimation(.snappy(duration: 0.2)) { searching.toggle() }; filter = ""; typing = searching } label: { Image(systemName: "magnifyingglass") }
                        .accessibilityLabel("Find in your library")
                    if model.link != nil {
                        Button { naming = true } label: { Image(systemName: "plus") }.accessibilityLabel("New playlist")
                    }
                }
                if searching {
                    SearchField(text: $filter, prompt: "Find in your library", focus: $typing).padding(.horizontal, 16)
                } else {
                    Chips(all: kinds, picked: $kind)
                }
            }
            .padding(.bottom, 10)
            .pageBackground()
        }
        .pageBackground()
        .toolbar(.hidden, for: .navigationBar)
        .navigationTitle("Library")
        .task(id: asked.isEmpty) { if !asked.isEmpty { known = await songsKnown() } }
        .namesPlaylist($naming) { title in
            Task {
                do {
                    try await model.makePlaylist(title)
                    kind = .playlists
                } catch {
                    model.error = error.localizedDescription
                }
            }
        }
        .editsPlaylist(renaming: $renaming, deleting: $deleting)
        // Another computer, maybe with another account: what's kept of that one, or nothing yet.
        .onChange(of: model.computers.current?.id) {
            library = store.remembered("library")
            onPC = store.remembered("pc-lists")
        }
        .onChange(of: model.listsChanged) { Task { await load() } }
        .onChange(of: model.connected) { if model.connected { Task { await load() } } }
        .task(id: youtube.signedIn) {
            model.tidyOldSubtitles()
            if library == nil { library = store.remembered("library") }
            if onPC == nil { onPC = store.remembered("pc-lists") }
            // With the computer off too: lists seen before whose songs are all here.
            if let library { await store.adopt(library.playlists + library.albums, from: nil) }
            if let onPC { store.adopt(onPC) }
            await load()
        }
    }

    @ViewBuilder private var page: some View {
        VStack(alignment: .leading, spacing: 14) {
            if !youtube.signedIn, !model.connected, kind == .playlists || kind == .albums {
                YouTubeCard().padding(.bottom, 6)
            }
            if !shown.isEmpty || kind == .playlists {
                HStack {
                    Text(shown.count == 1 ? "1 item" : "\(shown.count) items").font(.footnote).foregroundStyle(.secondary)
                    Spacer()
                    Button { withAnimation(.snappy(duration: 0.25)) { grid.toggle() } } label: {
                        Image(systemName: grid ? "list.bullet" : "square.grid.2x2").font(.body).foregroundStyle(.primary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(grid ? "Show as a list" : "Show as a grid")
                }
            }
            if grid {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 3), spacing: 16) { cards }
            } else {
                LazyVStack(spacing: 12) { cards }
            }
            if let note {
                Text(note).font(.footnote).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
            } else if waiting {
                ProgressView().frame(maxWidth: .infinity).padding(.top, 40)
            }
        }
        .padding(.horizontal, 16)
    }

    private var cards: some View {
        ForEach(shown) { card in
            NavigationLink { open(card) } label: {
                if !grid {
                    ListRow(card: card)
                } else if card.id == "LM" {
                    VStack(alignment: .leading, spacing: 6) {
                        LikedArt().aspectRatio(1, contentMode: .fit).clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        Text(card.title).font(.footnote.weight(.semibold)).lineLimit(1)
                    }
                } else {
                    ListTile(card: card)
                }
            }
            .buttonStyle(.plain)
            .contextMenu {
                if let list = store.savedList(card.id) {
                    Button("Remove download", systemImage: "trash", role: .destructive) { store.removeList(list.id) }
                }
                if card.isOwnPlaylist, model.link != nil, kind == .playlists {
                    Button("Rename", systemImage: "pencil") { renaming = card }
                    Button("Delete", systemImage: "trash", role: .destructive) { deleting = card }
                }
            }
        }
    }

    @ViewBuilder private func open(_ card: ListCard) -> some View {
        if kind == .onPC, let list = onPC?.first(where: { $0.id == card.id }) {
            FetchedSongs(title: list.title, key: "pc-\(list.id)", cover: list.cover, subtitle: list.subtitle, card: list.card) { from in
                SongList(songs: try await from.offline().first { $0.id == list.id }?.songs ?? list.songs)
            }
        } else {
            ListPage(card: card)
        }
    }

    private var shown: [ListCard] {
        switch kind {
        case .playlists: [.liked] + withDownloaded(library?.playlists ?? [], albums: false).filter { bare($0.id) != "LM" }
        case .albums: withDownloaded(library?.albums ?? [], albums: true)
        case .downloaded: store.lists.map(\.card)
        case .onPC: (onPC ?? []).map(\.card)
        }
    }

    /// The account's lists, after those downloaded here that aren't saved in it: a mix from Home, say.
    private func withDownloaded(_ lists: [ListCard], albums: Bool) -> [ListCard] {
        let saved = Set(lists.map { bare($0.id) })
        return store.lists.map(\.card).filter { ($0.kind == "album") == albums && !saved.contains(bare($0.id)) } + lists
    }

    /// YouTube Music writes a playlist's id with VL in front in some places, and without in others.
    private func bare(_ id: String) -> String { id.hasPrefix("VL") ? String(id.dropFirst(2)) : id }

    private var waiting: Bool {
        switch kind {
        case .playlists, .albums: library == nil && failed == nil && (youtube.signedIn || model.connected)
        case .downloaded: false
        case .onPC: onPC == nil && model.connected
        }
    }

    private var note: String? {
        switch kind {
        case .playlists: library == nil && (youtube.signedIn || model.connected) ? failed : nil
        case .albums: library == nil ? failed : shown.isEmpty ? "Albums you save in YouTube Music show here." : nil
        case .downloaded: shown.isEmpty ? "Playlists and albums you download show here. They play with no connection." : nil
        case .onPC: onPC?.isEmpty == true || (onPC == nil && !model.connected)
            ? "Playlists and albums you download in Reiner's Music on your computer show here, ready to download on this iPhone too." : nil
        }
    }

    private var asked: String { filter.trimmingCharacters(in: .whitespaces) }

    /// Songs downloaded, and those of every list opened or downloaded here: each once.
    private func songsKnown() async -> [Song] {
        let cards = [.liked] + (library?.playlists ?? []) + (library?.albums ?? [])
        var all = store.downloaded + store.lists.flatMap(\.songs) + (onPC ?? []).flatMap(\.songs)
        all += await store.rememberedSongs(cards.map { "\($0.kind)-\($0.id)" })
        var seen = Set<String>()
        return all.filter { !$0.id.isEmpty && seen.insert($0.id).inserted }
    }

    /// Every word typed is in one of `texts`, whatever the case or accents.
    private func matches(_ texts: String...) -> Bool {
        let all = texts.joined(separator: " ")
        return asked.split(separator: " ").allSatisfy { all.localizedStandardContains($0) }
    }

    /// What's found for the words typed, in place of the page: lists first, then songs.
    private var results: some View {
        var seen = Set<String>()
        let lists = ([.liked] + (library?.playlists ?? []) + (library?.albums ?? []) + store.lists.map(\.card) + (onPC ?? []).map(\.card))
            .filter { matches($0.title, $0.subtitle) && seen.insert($0.id == "VLLM" ? "LM" : $0.id).inserted }
        let songs = Array(known.filter { matches($0.title, $0.artist) }.prefix(60))
        return LazyVStack(alignment: .leading, spacing: 12) {
            if !lists.isEmpty {
                Text("Playlists and albums").font(.title3.bold())
                ForEach(lists) { card in
                    NavigationLink { ListPage(card: card) } label: { ListRow(card: card) }.buttonStyle(.plain)
                }
            }
            if !songs.isEmpty {
                Text("Songs").font(.title3.bold()).padding(.top, lists.isEmpty ? 0 : 8)
                ForEach(Array(songs.enumerated()), id: \.element.id) { i, song in
                    SongRow(song: song) { model.play(songs, at: i) }
                }
            }
            if lists.isEmpty, songs.isEmpty {
                ContentUnavailableView {
                    Label("Nothing in your library", systemImage: "magnifyingglass")
                } description: {
                    Text("No playlist, album or song you've opened here matches “\(asked)”. For new music, use the Search tab.")
                }
            }
        }
        .padding(.horizontal, 16)
    }

    private func load() async {
        let from = model.computers.current?.id
        // Changed here and not yet on the computer: what's kept shows it.
        if !model.connected, let kept: Library = store.remembered("library") {
            library = kept
            if !model.pendingEdits.isEmpty { return }
        }
        if model.connected, let computer = model.computer {
            let lists = try? await computer.offline()
            guard model.computers.current?.id == from else { return }
            if let new = lists {
                onPC = new
                store.remember(new, as: "pc-lists")
                store.adopt(new)
            } else if onPC == nil {
                onPC = []
            }
        }
        do {
            var new = try await model.fetch { try await $0.library() }
            guard model.computers.current?.id == from else { return }
            PlaylistCovers.apply(to: &new)
            library = new
            store.remember(new, as: "library")
            failed = nil
            await store.adopt(new.playlists + new.albums, from: model.connected ? model.computer : nil)
        } catch is CancellationError {
            return
        } catch {
            failed = library == nil ? error.localizedDescription : nil
        }
    }
}

/// A playlist or album, in a list.
struct ListRow: View {
    @EnvironmentObject var store: SongStore
    let card: ListCard

    var body: some View {
        HStack(spacing: 12) {
            Group {
                if card.id == "LM" {
                    LikedArt().clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                } else {
                    Cover(url: card.cover, corner: 4)
                }
            }
            .frame(width: 62, height: 62)
            VStack(alignment: .leading, spacing: 4) {
                Text(card.title).lineLimit(1)
                HStack(spacing: 5) {
                    if let list = store.savedList(card.id) {
                        let (here, of) = store.progress(list)
                        if here >= of { DownloadBadge() } else { Text("\(here)/\(of)").foregroundStyle(.gold) }
                    }
                    Text(about).foregroundStyle(.secondary).lineLimit(1)
                }
                .font(.footnote)
            }
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
    }

    private var about: String {
        let kind = card.kind == "album" ? "Album" : "Playlist"
        return card.subtitle.isEmpty || card.subtitle.hasPrefix(kind) ? (card.subtitle.isEmpty ? kind : card.subtitle) : "\(kind) • \(card.subtitle)"
    }
}
