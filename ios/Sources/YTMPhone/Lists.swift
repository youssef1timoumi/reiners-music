import LinkCore
import SwiftUI

struct Cover: View {
    @EnvironmentObject var store: SongStore
    var url: String?
    var songID: String?
    var size: CGFloat?
    var corner: CGFloat?

    var body: some View {
        Group {
            if url?.contains("/images/pbg/liked-music") == true { LikedArt() } else { picture }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: corner ?? (size == nil ? 14 : 6), style: .continuous))
        .accessibilityHidden(true)
    }

    private var picture: some View {
        AsyncImage(url: songID.flatMap { store.cover($0) } ?? url.flatMap { URL(string: $0) }) { image in
            image.resizable().scaledToFill()
        } placeholder: {
            ZStack {
                Rectangle().fill(.quaternary)
                Image(systemName: "music.note").foregroundStyle(.secondary)
            }
        }
    }
}

/// The app's own colors, the same as on the computer.
enum Art {
    static let liked = [Color(red: 1, green: 0.24, blue: 0.33), Color(red: 1, green: 0.54, blue: 0.24)]
    static let downloads = [Color(red: 0.35, green: 0.34, blue: 0.84), Color(red: 0.25, green: 0.61, blue: 1)]
}

/// Liked Music's cover, as the computer draws it: a heart echoing outward.
struct LikedArt: View {
    var body: some View {
        LinearGradient(colors: Art.liked, startPoint: .topLeading, endPoint: .bottomTrailing)
            .overlay {
                GeometryReader { at in
                    ZStack {
                        ForEach([(0.86, 0.1), (0.64, 0.16), (0.4, 1)], id: \.0) { size, alpha in
                            Image(systemName: "heart.fill")
                                .resizable().scaledToFit()
                                .frame(width: at.size.width * size)
                                .foregroundStyle(.white.opacity(alpha))
                        }
                    }
                    .frame(width: at.size.width, height: at.size.height)
                }
            }
    }
}

/// What marks something downloaded: an arrow landing in its tray.
struct DownloadBadge: View {
    var size: CGFloat = 14

    var body: some View {
        Image(systemName: "arrow.down.to.line")
            .font(.system(size: size * 0.6, weight: .heavy))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(
                LinearGradient(colors: Art.liked, startPoint: .bottomTrailing, endPoint: .topLeading),
                in: RoundedRectangle(cornerRadius: size * 0.32, style: .continuous)
            )
            .accessibilityElement()
            .accessibilityLabel("Downloaded")
    }
}

struct SongRow: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var store: SongStore
    let song: Song
    let play: () -> Void
    /// Takes it out of the playlist it's shown in, when that's one of yours.
    var remove: (() -> Void)?

    /// Offline, a song that isn't on the phone can't play: it's dimmed.
    private var playable: Bool { model.online || store.isHere(song) }

    var body: some View {
        Button(action: play) {
            HStack(spacing: 12) {
                ZStack {
                    Cover(url: song.cover, songID: song.id, size: 48)
                    if model.current?.id == song.id {
                        RoundedRectangle(cornerRadius: 6).fill(.black.opacity(0.45)).frame(width: 48, height: 48)
                        Image(systemName: "waveform").foregroundStyle(.red)
                            .symbolEffect(.variableColor.iterative, isActive: model.playing)
                    }
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(song.title).lineLimit(1).foregroundStyle(model.current?.id == song.id ? Color.red : Color.primary)
                    HStack(spacing: 4) {
                        if store.isDownloaded(song) {
                            DownloadBadge()
                        }
                        Text(song.artist).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
                if store.isWaiting(song) {
                    ProgressView().accessibilityLabel("Downloading")
                } else if let seconds = song.duration {
                    Text(String(format: "%d:%02d", seconds / 60, seconds % 60))
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
            }
            .opacity(playable ? 1 : 0.4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .swipeActions(edge: .leading, allowsFullSwipe: true) {
            Button { model.playNext([song]) } label: { Label("Play next", systemImage: "text.insert") }.tint(.orange)
            Button { model.addToQueue([song]) } label: { Label("Add to queue", systemImage: "text.append") }.tint(.indigo)
        }
        .swipeActions(allowsFullSwipe: remove == nil) {
            if let remove {
                Button(role: .destructive, action: remove) { Label("Remove from playlist", systemImage: "minus.circle") }
            } else if store.isDownloaded(song) {
                Button("Remove", role: .destructive) { store.delete(song) }
            } else if !store.isWaiting(song) {
                Button("Download") { model.download([song]) }.tint(.red)
            }
        }
        .contextMenu {
            Button("Play next", systemImage: "text.insert") { model.playNext([song]) }
            Button("Add to queue", systemImage: "text.append") { model.addToQueue([song]) }
            if !song.id.isEmpty {
                Button("Add to playlist…", systemImage: "plus.circle") { model.adding = Adding(songs: [song]) }
            }
            if let remove {
                Button("Remove from this playlist", systemImage: "minus.circle", role: .destructive, action: remove)
            }
            Divider()
            if store.isDownloaded(song) {
                Button("Remove download", systemImage: "trash", role: .destructive) { store.delete(song) }
            } else {
                Button("Download", systemImage: "arrow.down.circle") { model.download([song]) }
            }
        }
    }
}

struct SongRows: View {
    @EnvironmentObject var model: AppModel
    let songs: [Song]
    var remove: ((Int) -> Void)?

    var body: some View {
        ForEach(Array(songs.enumerated()), id: \.offset) { i, song in
            SongRow(song: song, play: { model.play(songs, at: i) }, remove: remove.map { remove in { remove(i) } })
        }
    }
}

/// Offline, or on the server: a small pill at the top, not a bar. A tap says more.
struct OfflineBanner: View {
    @EnvironmentObject var model: AppModel
    @State private var more = false

    private var state: (text: String, icon: String, color: Color, detail: String)? {
        if model.linked, !model.online {
            return ("Offline", "wifi.slash", .orange, "Your downloads still play. The rest comes back when your computer or server is reachable.")
        }
        if model.link != nil, !model.connected, model.serverUp {
            return ("On your server", "server.rack", .blue, "Your computer is off, so search, playlists and lyrics come from your server. Music plays on this iPhone.")
        }
        return nil
    }

    var body: some View {
        if let state {
            Button { more.toggle() } label: {
                Label(state.text, systemImage: state.icon)
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .background(state.color.opacity(0.18), in: Capsule())
                    .foregroundStyle(state.color)
            }
            .buttonStyle(.plain)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 4)
            .popover(isPresented: $more) {
                Text(state.detail).font(.footnote).padding().frame(maxWidth: 280).presentationCompactAdaptation(.popover)
            }
            .transition(.opacity)
            .accessibilityHint(state.detail)
        }
    }
}

struct LinkFirst: View {
    var body: some View {
        ScrollView {
            VStack(spacing: 28) {
                VStack(spacing: 12) {
                    Image(systemName: "laptopcomputer.and.iphone")
                        .font(.system(size: 54, weight: .semibold))
                        .foregroundStyle(LinearGradient(colors: [.red, .orange], startPoint: .topLeading, endPoint: .bottomTrailing))
                    Text("Your music, everywhere").font(.title2.bold())
                    Text("Sign in with Google here and in Reiner's Music on your computer. Your devices find each other, from anywhere.")
                        .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                }
                SignInCard()
                VStack(spacing: 6) {
                    Label("Or link with a code", systemImage: "qrcode.viewfinder").font(.footnote.weight(.semibold))
                    Text("In Reiner's Music on your computer, open Settings › Connections, turn on Phone link, and scan the code with the Camera app.")
                        .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                }
            }
            .padding(24)
            .padding(.top, 30)
        }
    }
}

/// A big square tile: a list's cover, title and what it is.
struct ListTile: View {
    @EnvironmentObject var store: SongStore
    let card: ListCard

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Cover(url: card.cover, corner: 10)
                .aspectRatio(1, contentMode: .fit)
                .overlay(alignment: .bottomTrailing) { badge }
            Text(card.title).font(.subheadline.weight(.semibold)).lineLimit(1)
            if !card.subtitle.isEmpty {
                Text(card.subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .contentShape(Rectangle())
    }

    /// Downloaded: the badge, or how many are here so far.
    @ViewBuilder private var badge: some View {
        if let list = store.savedList(card.id) {
            let (here, of) = store.progress(list)
            Group {
                if here >= of {
                    DownloadBadge(size: 22)
                } else {
                    Label("\(here)/\(of)", systemImage: "arrow.down")
                        .font(.caption2.weight(.bold))
                        .padding(.horizontal, 7).padding(.vertical, 4)
                        .background(Capsule().fill(.red))
                        .accessibilityLabel("\(here) of \(of) downloaded")
                }
            }
            .padding(6)
            .shadow(color: .black.opacity(0.4), radius: 4)
        }
    }
}

struct LibraryView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var store: SongStore
    @State private var library: Library?
    @State private var onPC: [OfflineList]?
    @State private var failed: String?
    @State private var kind = Kind.playlists
    @State private var naming = false
    @State private var renaming: ListCard?
    @State private var deleting: ListCard?
    @State private var filter = ""

    enum Kind: String, CaseIterable { case playlists = "Playlists", albums = "Albums", onPC = "On PC" }

    private let liked = ListCard(kind: "playlist", id: "LM", title: "Liked music", subtitle: "")
    private let columns = [GridItem(.flexible(), spacing: 14), GridItem(.flexible(), spacing: 14)]

    var body: some View {
        Group {
            if !model.linked {
                LinkFirst()
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 22) {
                        Text(greeting).font(.title.bold()).padding(.top, 4)
                        shortcuts
                        if !store.lists.isEmpty { downloadedRow }
                        chips
                        if let failed, library == nil {
                            Text(failed).font(.footnote).foregroundStyle(.secondary)
                        }
                        if kind == .onPC {
                            pcLists
                        } else if library != nil {
                            LazyVGrid(columns: columns, spacing: 18) {
                                ForEach(shown) { card in
                                    NavigationLink { songs(card) } label: { ListTile(card: card) }
                                        .buttonStyle(.plain)
                                        .contextMenu {
                                            if card.isOwnPlaylist {
                                                Button("Rename", systemImage: "pencil") { renaming = card }
                                                Button("Delete", systemImage: "trash", role: .destructive) { deleting = card }
                                            }
                                        }
                                }
                            }
                            if shown.isEmpty {
                                Text(filter.isEmpty ? "Nothing here yet." : "No \(kind.rawValue.lowercased()) match.")
                                    .font(.footnote).foregroundStyle(.secondary).frame(maxWidth: .infinity)
                            }
                        } else if failed == nil {
                            ProgressView().frame(maxWidth: .infinity)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 20)
                }
                .refreshable { await load() }
                .searchable(text: $filter, prompt: "Find in your library")
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) { OfflineBanner() }
        .navigationTitle("Library")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if model.link != nil {
                Button { naming = true } label: { Image(systemName: "plus") }.accessibilityLabel("New playlist")
            }
        }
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
        .onChange(of: model.listsChanged) { Task { await load() } }
        .task(id: model.link) {
            if library == nil { library = store.remembered("library") }
            if onPC == nil { onPC = store.remembered("pc-lists") }
            // With the computer off too: lists seen before whose songs are all here.
            if let library { await store.adopt(library.playlists + library.albums, from: nil) }
            if let onPC { store.adopt(onPC) }
            await load()
        }
    }

    private var shown: [ListCard] {
        guard let library else { return [] }
        let all = kind == .playlists ? library.playlists.filter { $0.id != "LM" && $0.id != "VLLM" } : library.albums
        let text = filter.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return all }
        return all.filter { $0.title.localizedCaseInsensitiveContains(text) || $0.subtitle.localizedCaseInsensitiveContains(text) }
    }

    /// Downloaded playlists and albums, side by side: they play with the computer off.
    private var downloadedRow: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Downloaded").font(.title3.bold())
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 14) {
                    ForEach(store.lists) { list in
                        NavigationLink { songs(list.card) } label: { ListTile(card: list.card).frame(width: 140) }
                            .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    /// Good morning, afternoon or evening, as the hour goes.
    private var greeting: String {
        switch Calendar.current.component(.hour, from: Date()) {
        case 5 ..< 12: "Good morning"
        case 12 ..< 18: "Good afternoon"
        default: "Good evening"
        }
    }

    /// Liked music, downloads, the computer's songs and the first lists, two by two: the
    /// quick way back to what's played most.
    private var shortcuts: some View {
        let quick = Array((library?.playlists ?? []).filter { $0.id != "LM" && $0.id != "VLLM" }.prefix(3))
        return LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
            NavigationLink { songs(liked) } label: {
                Shortcut(title: "Liked music", icon: "heart.fill", colors: Art.liked)
            }
            NavigationLink { DownloadsView() } label: {
                Shortcut(title: "Downloads", icon: "arrow.down", colors: Art.downloads, count: store.downloaded.count)
            }
            NavigationLink {
                FetchedSongs(title: "Songs on your computer", key: "pc-downloads") { SongList(songs: try await $0.downloads()) }
            } label: {
                Shortcut(title: "On your computer", icon: "desktopcomputer", colors: [.teal, .green])
            }
            ForEach(quick) { card in
                NavigationLink { songs(card) } label: { Shortcut(title: card.title, cover: card.cover) }
            }
        }
        .buttonStyle(.plain)
    }

    /// Playlists, albums or what's on the computer: chips, as on the big music apps.
    private var chips: some View {
        HStack(spacing: 8) {
            ForEach(Kind.allCases, id: \.self) { k in
                Button { withAnimation(.snappy) { kind = k } } label: {
                    Text(k.rawValue)
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 14).padding(.vertical, 7)
                        .background(Capsule().fill(kind == k ? Color.red : Color.white.opacity(0.1)))
                        .foregroundStyle(kind == k ? .white : .primary)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(kind == k ? .isSelected : [])
            }
        }
    }

    private func songs(_ card: ListCard) -> some View {
        FetchedSongs(title: card.title, key: "\(card.kind)-\(card.id)", cover: card.cover, subtitle: card.subtitle, card: card) {
            try await $0.list(card)
        }
    }

    /// Playlists and albums downloaded on the computer: each opens to download here too.
    @ViewBuilder private var pcLists: some View {
        let text = filter.trimmingCharacters(in: .whitespaces)
        let lists = (onPC ?? []).filter { text.isEmpty || $0.title.localizedCaseInsensitiveContains(text) }
        if onPC == nil {
            ProgressView().frame(maxWidth: .infinity)
        } else if lists.isEmpty {
            Text(text.isEmpty ? "Playlists and albums you download in Reiner's Music on your computer show here, ready to download on this iPhone too." : "None match.")
                .font(.footnote).foregroundStyle(.secondary).frame(maxWidth: .infinity)
        } else {
            LazyVGrid(columns: columns, spacing: 18) {
                ForEach(lists) { list in
                    NavigationLink {
                        FetchedSongs(title: list.title, key: "pc-\(list.id)", cover: list.cover, subtitle: list.subtitle, card: list.card) { pc in
                            SongList(songs: try await pc.offline().first { $0.id == list.id }?.songs ?? list.songs)
                        }
                    } label: {
                        ListTile(card: list.card)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func load() async {
        guard let computer = model.computer else { return }
        async let lists = try? computer.offline()
        if let new = await lists {
            onPC = new
            store.remember(new, as: "pc-lists")
            store.adopt(new)
        } else if onPC == nil {
            onPC = []
        }
        do {
            let new = try await computer.library()
            library = new
            store.remember(new, as: "library")
            failed = nil
            await store.adopt(new.playlists + new.albums, from: computer)
        } catch is CancellationError {
            return
        } catch {
            failed = library == nil ? error.localizedDescription : nil
        }
    }

    /// A quick-access tile: a picture (or a colored icon) on the left, the name beside it.
    private struct Shortcut: View {
        let title: String
        var icon: String?
        var colors: [Color] = []
        var count: Int?
        var cover: String?

        var body: some View {
            HStack(spacing: 10) {
                Group {
                    if let icon {
                        LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing)
                            .overlay(Image(systemName: icon).font(.title3.weight(.bold)).foregroundStyle(.white))
                    } else {
                        Cover(url: cover, corner: 0)
                    }
                }
                .frame(width: 56, height: 56)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.footnote.weight(.bold)).lineLimit(2).multilineTextAlignment(.leading)
                    if let count, count > 0 {
                        Text("\(count) songs").font(.caption2).foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
            }
            .frame(height: 56)
            .background(Color.white.opacity(0.08))
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .contentShape(Rectangle())
        }
    }
}

/// Songs the computer gives, with Play, Shuffle and Download for all of them. Kept, so
/// they show offline too.
struct FetchedSongs: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var store: SongStore
    let title: String
    let key: String
    var cover: String?
    var subtitle = ""
    /// The playlist or album these are, to keep as one when downloaded.
    var card: ListCard?
    let fetch: @Sendable (PCClient) async throws -> SongList
    @State private var list: SongList?
    @State private var adding = false
    @State private var renaming: ListCard?
    @State private var deleting: ListCard?
    /// The name it was given here.
    @State private var newTitle: String?
    @Environment(\.dismiss) private var dismiss
    /// Changes made here: a load begun before one is out of date.
    @State private var edits = 0

    private var songs: [Song]? { list?.songs }
    /// One of your playlists, with the computer there to change it.
    private var editable: Bool { list?.owned == true && card != nil && model.connected }
    @State private var failed: String?

    var body: some View {
        List {
            header.listRowSeparator(.hidden).listRowBackground(Color.clear)
            if let songs {
                if editable {
                    Button { adding = true } label: {
                        Label("Add songs", systemImage: "plus").font(.subheadline.weight(.semibold))
                    }
                }
                SongRows(songs: songs, remove: editable ? { remove($0) } : nil)
            } else if let failed {
                Text(failed).foregroundStyle(.secondary)
            } else {
                ProgressView().frame(maxWidth: .infinity)
            }
        }
        .listStyle(.plain)
        .safeAreaInset(edge: .top, spacing: 0) { OfflineBanner() }
        .navigationTitle(newTitle ?? title)
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await load() }
        .toolbar {
            if editable, var card {
                Menu {
                    Button("Add songs", systemImage: "plus") { adding = true }
                    Button("Rename", systemImage: "pencil") {
                        card.title = newTitle ?? title
                        renaming = card
                    }
                    Button("Delete playlist", systemImage: "trash", role: .destructive) { deleting = card }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .accessibilityLabel("Playlist options")
            }
        }
        .editsPlaylist(renaming: $renaming, deleting: $deleting, renamed: { newTitle = $0 }, deleted: { dismiss() })
        .sheet(isPresented: $adding, onDismiss: { Task { await load() } }) {
            if let card { AddSongs(card: card, there: Set((songs ?? []).map(\.id))) }
        }
        .task {
            if list == nil {
                let kept: [Song]? = card.flatMap { store.savedList($0.id)?.songs } ?? store.remembered(key)
                list = kept.map { SongList(songs: $0) }
            }
            await load()
        }
    }

    private var header: some View {
        VStack(spacing: 12) {
            if let cover {
                Cover(url: cover, corner: 12).frame(width: 180, height: 180).shadow(color: .black.opacity(0.4), radius: 16, y: 8)
            }
            VStack(spacing: 2) {
                Text(newTitle ?? title).font(.title3.bold()).multilineTextAlignment(.center)
                Text(summary).font(.caption).foregroundStyle(.secondary)
            }
            HStack(spacing: 10) {
                Button { model.play(songs ?? [], at: 0) } label: {
                    Label("Play", systemImage: "play.fill").lineLimit(1).minimumScaleFactor(0.8).frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .contextMenu {
                    Button("Play next", systemImage: "text.insert") { model.playNext(songs ?? []) }
                    Button("Add to queue", systemImage: "text.append") { model.addToQueue(songs ?? []) }
                    if let songs, songs.count <= 200 {
                        Button("Add to playlist…", systemImage: "plus.circle") { model.adding = Adding(songs: songs) }
                    }
                }
                Button { model.playShuffled(songs ?? []) } label: {
                    Label("Shuffle", systemImage: "shuffle").lineLimit(1).minimumScaleFactor(0.8).frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .contextMenu {
                    Button("Play next", systemImage: "text.insert") { model.playNext(songs ?? []) }
                    Button("Add to queue", systemImage: "text.append") { model.addToQueue(songs ?? []) }
                }
                downloadAll
            }
            .controlSize(.large)
            .disabled(songs?.isEmpty ?? true)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
    }

    private var summary: String {
        guard let songs else { return subtitle }
        let here = songs.filter(store.isDownloaded).count
        var parts = [subtitle, "\(songs.count) songs"].filter { !$0.isEmpty }
        if here > 0 { parts.append("\(here) downloaded") }
        return parts.joined(separator: " · ")
    }

    @ViewBuilder private var downloadAll: some View {
        let songs = songs ?? []
        let left = songs.filter { !store.isDownloaded($0) }
        let going = songs.filter(store.isWaiting).count
        let done = !songs.isEmpty && left.isEmpty && (card == nil || store.savedList(card!.id) != nil)
        Button {
            if going > 0 {
                // Tapped while it downloads: this list's downloads stop.
                store.stop(songs)
            } else if let card {
                model.download(list: card, songs: songs)
            } else {
                model.download(left)
            }
        } label: {
            if going > 0 {
                ZStack {
                    ProgressView()
                    Image(systemName: "stop.fill").font(.system(size: 8))
                }
            } else {
                Image(systemName: done ? "checkmark.circle.fill" : "arrow.down.circle")
            }
        }
        .buttonStyle(.bordered)
        // Every song here already, but not kept as a playlist yet: a tap keeps it as one.
        .disabled(done)
        .accessibilityLabel(going > 0 ? "Stop downloading \(going) songs" : done ? "Downloaded" : "Download all")
    }

    private func load() async {
        guard let computer = model.source else { return }
        let before = edits
        do {
            let got = try await fetch(computer)
            guard before == edits else { return }
            list = got
            let new = got.songs
            store.remember(new, as: key)
            failed = nil
            // Every song here already: it's a downloaded playlist.
            if let card, store.savedList(card.id) == nil, !new.isEmpty, new.allSatisfy(store.isDownloaded) {
                store.keepList(card, songs: new)
            }
            // Kept downloaded: what's been added since comes too.
            else if let card, store.savedList(card.id) != nil {
                store.keepList(card, songs: new)
                model.download(new.filter { !store.isDownloaded($0) })
            }
        } catch is CancellationError {
            return
        } catch {
            if songs == nil { failed = error.localizedDescription }
        }
    }

    /// Out of the playlist at once, here; back if the computer couldn't do it.
    private func remove(_ i: Int) {
        guard let card, let was = list, was.songs.indices.contains(i) else { return }
        let song = was.songs[i], entry = was.entry(i)
        edits += 1
        withAnimation { list?.remove(at: i) }
        Task {
            do {
                try await model.take(song, entry: entry, outOf: card)
                let left = list?.songs ?? []
                store.remember(left, as: key)
                if store.savedList(card.id) != nil { store.keepList(card, songs: left) }
            } catch {
                model.error = error.localizedDescription
                edits += 1
                await load()
            }
        }
    }
}

struct SearchView: View {
    @EnvironmentObject var model: AppModel
    @AppStorage("recent searches") private var recentText = ""
    @State private var text = ""
    @State private var songs: [Song] = []
    @State private var searching = false

    private var recent: [String] { recentText.split(separator: "\n").map(String.init) }

    var body: some View {
        Group {
            if !model.linked {
                LinkFirst()
            } else if !model.online {
                ContentUnavailableView("Search needs your computer or server", systemImage: "wifi.slash",
                                       description: Text("Your downloads still play from the Library tab."))
            } else {
                List {
                    if searching { ProgressView().frame(maxWidth: .infinity) }
                    if songs.isEmpty, !searching, !recent.isEmpty {
                        Section("Recent") {
                            ForEach(recent, id: \.self) { query in
                                Button {
                                    text = query
                                    search()
                                } label: {
                                    Label(query, systemImage: "clock.arrow.circlepath").foregroundStyle(.primary)
                                }
                            }
                            Button("Clear", role: .destructive) { recentText = "" }
                        }
                    }
                    SongRows(songs: songs)
                }
                .listStyle(.plain)
            }
        }
        .navigationTitle("Search")
        .searchable(text: $text, prompt: "Songs, artists")
        .onSubmit(of: .search) { search() }
    }

    private func search() {
        let query = text.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty, let computer = model.source else { return }
        recentText = ([query] + recent.filter { $0 != query }).prefix(8).joined(separator: "\n")
        searching = true
        Task {
            do {
                let found = try await computer.search(query)
                if query == text.trimmingCharacters(in: .whitespaces) { songs = found }
            } catch {
                model.error = error.localizedDescription
            }
            searching = false
        }
    }
}

struct DownloadsView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var store: SongStore
    @State private var filter = ""
    @State private var clearing = false
    @State private var removing: SavedList?

    private var shown: [Song] {
        let text = filter.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return store.downloaded }
        return store.downloaded.filter { $0.title.localizedCaseInsensitiveContains(text) || $0.artist.localizedCaseInsensitiveContains(text) }
    }

    var body: some View {
        List {
            progress
            playlists
            songs
        }
        .listStyle(.plain)
        .overlay {
            if store.downloaded.isEmpty, store.waiting.isEmpty, store.downloading.isEmpty {
                ContentUnavailableView {
                    Label("No downloads yet", systemImage: "arrow.down.circle")
                } description: {
                    Text("Tap the download button on a song, album or playlist to keep it on this iPhone. It plays without Wi-Fi or your computer.")
                }
            }
        }
        .searchable(text: $filter, prompt: "Find in downloads")
        .toolbar {
            if !store.downloaded.isEmpty {
                Menu {
                    Button("Resync", systemImage: "arrow.triangle.2.circlepath") { Task { await model.resync() } }
                        .disabled(store.resyncing != nil)
                    Button("Remove all downloads", systemImage: "trash", role: .destructive) { clearing = true }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
            }
        }
        .confirmationDialog("Remove \(removing?.card.title ?? "")?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), titleVisibility: .visible) {
            Button("Remove download", role: .destructive) {
                if let removing { store.removeList(removing.id) }
            }
        } message: {
            Text("Its songs leave this iPhone, but for those in another downloaded playlist.")
        }
        .confirmationDialog("Remove all downloads?", isPresented: $clearing, titleVisibility: .visible) {
            Button("Remove all", role: .destructive) { store.deleteAll() }
        } message: {
            Text("They won't play without your computer anymore.")
        }
        .navigationTitle("Downloads")
    }

    @ViewBuilder private var progress: some View {
        if let (done, of) = store.resyncing {
            Section {
                HStack {
                    ProgressView()
                    Text("Resyncing · \(done) of \(of)").font(.subheadline)
                    Spacer()
                }
            }
        } else if let said = store.resynced {
            Section {
                Label(said, systemImage: "checkmark.circle.fill")
                    .font(.subheadline)
                    .foregroundStyle(.green)
            }
        } else if !store.downloaded.isEmpty, store.waiting.isEmpty, store.downloading.isEmpty {
            Section {
                Button { Task { await model.resync() } } label: {
                    Label("Resync downloads", systemImage: "arrow.triangle.2.circlepath")
                        .font(.subheadline.weight(.semibold))
                }
                .tint(.red)
            } footer: {
                Text("Fixes broken songs, gets lyrics and new playlist songs.")
            }
        }
        if !store.waiting.isEmpty || !store.downloading.isEmpty {
            Section {
                HStack {
                    ProgressView()
                    Text("Downloading \(store.downloading.count + store.waiting.count) songs").font(.subheadline)
                    Spacer()
                    Button("Stop") { store.cancelWaiting() }.font(.subheadline)
                }
            }
        }
    }

    @ViewBuilder private var playlists: some View {
        if !store.lists.isEmpty, filter.isEmpty {
            Section("Playlists and albums") {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 14) {
                        ForEach(store.lists) { list in tile(list) }
                    }
                    .padding(.vertical, 4)
                }
                .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 8, trailing: 0))
                .listRowSeparator(.hidden)
            }
        }
    }

    private func tile(_ list: SavedList) -> some View {
        let card = list.card
        return NavigationLink {
            FetchedSongs(title: card.title, key: "\(card.kind)-\(card.id)", cover: card.cover, subtitle: card.subtitle, card: card) {
                try await $0.list(card)
            }
        } label: {
            ListTile(card: card).frame(width: 130)
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button("Remove download", systemImage: "trash", role: .destructive) { removing = list }
        }
    }

    private var summary: String {
        let size = ByteCountFormatter.string(fromByteCount: store.used, countStyle: .file)
        return "\(store.downloaded.count) songs · \(size) on this iPhone"
    }

    @ViewBuilder private var songs: some View {
        if !store.downloaded.isEmpty {
            Section {
                HStack(spacing: 10) {
                    Button { model.play(shown, at: 0) } label: {
                        Label("Play", systemImage: "play.fill").lineLimit(1).minimumScaleFactor(0.8).frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    Button { model.playShuffled(shown) } label: {
                        Label("Shuffle", systemImage: "shuffle").lineLimit(1).minimumScaleFactor(0.8).frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                }
                .controlSize(.large)
                .listRowSeparator(.hidden)
                SongRows(songs: shown)
            } header: {
                if !store.lists.isEmpty, filter.isEmpty { Text("All songs") }
            } footer: {
                Text(summary)
            }
        }
    }
}

struct ComputerView: View {
    @EnvironmentObject var model: AppModel
    @State private var unlinking = false
    @State private var unlinkingServer = false

    var body: some View {
        Group {
            if !model.linked {
                LinkFirst()
            } else {
                List {
                    AccountSection()
                    if model.link != nil { computerSections }
                    if let server = model.serverLink, model.account == nil { serverSection(server) }
                }
                .confirmationDialog("Unlink \(model.computerName)?", isPresented: $unlinking, titleVisibility: .visible) {
                    Button("Unlink", role: .destructive) { model.unlink() }
                } message: {
                    Text("Your downloads stay. To link again, scan the code in Reiner's Music.")
                }
                .confirmationDialog("Unlink the server?", isPresented: $unlinkingServer, titleVisibility: .visible) {
                    Button("Unlink", role: .destructive) { model.unlinkServer() }
                } message: {
                    Text("Your downloads stay. To link again, you need a new server code.")
                }
            }
        }
        .navigationTitle("Devices")
    }

    private func serverSection(_ link: PairLink) -> some View {
        Section {
            HStack(spacing: 14) {
                Image(systemName: "server.rack")
                    .font(.title2)
                    .frame(width: 56, height: 56)
                    .background(Circle().fill(Color.white.opacity(0.08)))
                VStack(alignment: .leading, spacing: 4) {
                    Text("Your server").font(.headline)
                    Label(model.serverUp ? "Reachable" : "Not reachable", systemImage: model.serverUp ? "checkmark.circle.fill" : "wifi.slash")
                        .font(.caption)
                        .foregroundStyle(model.serverUp ? .green : .orange)
                    Text(link.hosts.first ?? "").font(.caption2).foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 4)
            Button("Unlink the server", role: .destructive) { unlinkingServer = true }
        } header: {
            Text("Server")
        } footer: {
            Text("When your computer is off, search, playlists, downloads and lyrics come from here. It plays nothing itself: music plays on this iPhone.")
        }
    }

    @ViewBuilder private var computerSections: some View {
                    Section {
                        HStack(spacing: 14) {
                            Image(systemName: "desktopcomputer")
                                .font(.title)
                                .frame(width: 56, height: 56)
                                .background(Circle().fill(Color.white.opacity(0.08)))
                            VStack(alignment: .leading, spacing: 4) {
                                Text(model.computerName).font(.headline)
                                Label(model.connected ? "Connected" : "Not reachable",
                                      systemImage: model.connected ? "checkmark.circle.fill" : "wifi.slash")
                                    .font(.caption)
                                    .foregroundStyle(model.connected ? .green : .orange)
                            }
                        }
                        .padding(.vertical, 4)
                        if let pc = model.pc, !pc.title.isEmpty, model.connected {
                            LabeledContent(pc.playing ? "Playing" : "Paused", value: "\(pc.title) · \(pc.artist)")
                        }
                    }
                    Section("Play on") {
                        DeviceCard(output: .phone, name: "This iPhone", icon: "iphone", note: "Plays on this phone, with or without Wi-Fi")
                            .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
                            .listRowBackground(Color.clear)
                        ComputerCard()
                            .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
                            .listRowBackground(Color.clear)
                    }
                    Section {
                        Button("Unlink this computer", role: .destructive) { unlinking = true }
                    }
    }
}
