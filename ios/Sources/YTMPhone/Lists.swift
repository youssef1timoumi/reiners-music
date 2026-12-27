import LinkCore
import PhotosUI
import SwiftUI

struct Cover: View {
    @EnvironmentObject var store: SongStore
    var url: String?
    var songID: String?
    var size: CGFloat?
    var corner: CGFloat?
    /// As wide as the screen.
    var big = false

    var body: some View {
        Group {
            if url?.contains("/images/pbg/liked-music") == true { LikedArt() } else { picture }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: corner ?? (size == nil ? 14 : 6), style: .continuous))
        .accessibilityHidden(true)
    }

    private var picture: some View {
        // Three pixels to a point, at most. One of no given size is a tile, or bigger.
        Picture(url: songID.flatMap { store.cover($0) } ?? url.flatMap { URL(string: $0) }, pixels: size.map { Int($0 * 3) } ?? (big ? 1200 : 600))
    }
}

/// What the app's own lists are drawn in.
enum Art {
    static let liked = [Color(red: 0.45, green: 0.33, blue: 0.95), Color(red: 0.9, green: 0.5, blue: 0.85)]
    static let downloads = [Color.gold, Color.deepGold]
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

/// What marks something downloaded.
struct DownloadBadge: View {
    var size: CGFloat = 14

    var body: some View {
        Image(systemName: "arrow.down.circle.fill")
            .symbolRenderingMode(.palette)
            .font(.system(size: size, weight: .semibold))
            .foregroundStyle(.black, .gold)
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
    /// Not where every song is downloaded.
    var marked = true

    /// Offline, a song that isn't on the phone can't play: it's dimmed.
    private var playable: Bool { model.net || model.online || store.isHere(song) }
    private var now: Bool { model.current?.id == song.id }

    var body: some View {
        HStack(spacing: 4) {
            Button(action: play) {
                HStack(spacing: 12) {
                    Cover(url: song.cover, songID: song.id, size: 50, corner: 4)
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            if now {
                                PlayingBars(playing: model.playing)
                            }
                            Text(song.title).lineLimit(1)
                        }
                        .foregroundStyle(now ? Color.gold : Color.primary)
                        HStack(spacing: 5) {
                            if marked, store.isDownloaded(song) { DownloadBadge(size: 12) }
                            Text(song.artist).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if store.isWaiting(song) {
                ProgressView().controlSize(.small).frame(width: 36, height: 44).accessibilityLabel("Downloading")
            } else {
                Menu { actions } label: {
                    Image(systemName: "ellipsis").font(.body).foregroundStyle(.secondary)
                        .frame(width: 36, height: 44).contentShape(Rectangle())
                }
                .accessibilityLabel("More for \(song.title)")
            }
        }
        .opacity(playable ? 1 : 0.4)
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
                Button("Download") { model.download([song]) }.tint(.blue)
            }
        }
        .contextMenu { actions }
    }

    @ViewBuilder private var actions: some View {
        if store.isWaiting(song) {
            Button("Stop downloading", systemImage: "stop.circle") { store.stop([song]) }
        } else if !store.isDownloaded(song) {
            Button("Download", systemImage: "arrow.down.circle") { model.download([song]) }
        }
        Button("Play next", systemImage: "text.insert") { model.playNext([song]) }
        Button("Add to queue", systemImage: "text.append") { model.addToQueue([song]) }
        if !song.id.isEmpty, model.link != nil {
            Button("Add to playlist…", systemImage: "plus.circle") { model.adding = Adding(songs: [song]) }
        }
        if store.isDownloaded(song) {
            Divider()
            Button("Remove download", systemImage: "trash", role: .destructive) { store.delete(song) }
        }
        if let remove {
            Button("Remove from this playlist", systemImage: "minus.circle", role: .destructive, action: remove)
        }
    }
}

struct SongRows: View {
    @EnvironmentObject var model: AppModel
    let songs: [Song]
    var remove: ((Int) -> Void)?
    var marked = true

    var body: some View {
        ForEach(Array(songs.enumerated()), id: \.offset) { i, song in
            SongRow(song: song, play: { model.play(songs, at: i) }, remove: remove.map { remove in { remove(i) } }, marked: marked)
                .songRow()
        }
    }
}

/// A big square tile: a list's cover, title and what it is.
struct ListTile: View {
    @EnvironmentObject var store: SongStore
    let card: ListCard

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Cover(url: card.cover, corner: 6)
                .aspectRatio(1, contentMode: .fit)
                .overlay(alignment: .bottomTrailing) { badge }
            Text(card.title).font(.footnote.weight(.semibold)).lineLimit(1)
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
                        .foregroundStyle(.black)
                        .background(Capsule().fill(.gold))
                        .accessibilityLabel("\(here) of \(of) downloaded")
                }
            }
            .padding(6)
            .shadow(color: .black.opacity(0.4), radius: 4)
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
    let fetch: @Sendable (any MusicSource) async throws -> SongList
    @State private var list: SongList?
    @State private var adding = false
    @State private var renaming: ListCard?
    @State private var deleting: ListCard?
    /// The name it was given here.
    @State private var newTitle: String?
    @Environment(\.dismiss) private var dismiss
    /// Changes made here: a load begun before one is out of date.
    @State private var edits = 0
    @State private var headerShown = true
    @State private var toDiscord = false
    /// A picture given here, and the picker for it.
    @State private var newCover: String?
    @State private var pickingCover = false
    @State private var coverPick: PhotosPickerItem?
    @State private var changingCover = false

    private var songs: [Song]? { list?.songs }
    /// The cover to show: one given here, till YouTube Music has it.
    private var shownCover: String? { PlaylistCovers.shown(card?.id, newCover ?? cover) }
    /// One of your playlists, with the computer there to change it.
    private var editable: Bool {
        guard let card, list != nil, model.link != nil else { return false }
        return list?.owned == true || (list?.owned == nil && card.isOwnPlaylist)
    }
    @State private var failed: String?

    var body: some View {
        List {
            header.listRowSeparator(.hidden).listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
                .onAppear { headerShown = true }
                .onDisappear { headerShown = false }
            if let songs {
                if editable {
                    Button { adding = true } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "plus").font(.title3).foregroundStyle(.secondary)
                                .frame(width: 50, height: 50)
                                .background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(Color.card))
                            Text("Add songs")
                        }
                    }
                    .buttonStyle(.plain)
                    .songRow()
                }
                SongRows(songs: songs, remove: editable ? { remove($0) } : nil)
            } else if let failed {
                Text(failed).foregroundStyle(.secondary)
            } else {
                ProgressView().frame(maxWidth: .infinity)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background { CoverWash(url: shownCover ?? songs?.first?.cover, liked: card?.id == "LM") }
        .clearOfPlayer()
        .navigationTitle(newTitle ?? title)
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await load() }
        .toolbar {
            // The page says its name already: the bar does once that's scrolled away.
            ToolbarItem(placement: .principal) {
                Text(newTitle ?? title).font(.headline).lineLimit(1)
                    .opacity(headerShown ? 0 : 1)
                    .animation(.easeInOut(duration: 0.2), value: headerShown)
            }
        }
        .editsPlaylist(renaming: $renaming, deleting: $deleting, renamed: { newTitle = $0 }, deleted: { dismiss() })
        .photosPicker(isPresented: $pickingCover, selection: $coverPick, matching: .images, photoLibrary: .shared())
        .onChange(of: coverPick) { _, item in
            guard let item, let card else { return }
            coverPick = nil
            changingCover = true
            Task {
                defer { changingCover = false }
                do {
                    guard let data = try await item.loadTransferable(type: Data.self), let image = UIImage(data: data) else {
                        throw LinkError.refused("That picture can't be used.")
                    }
                    newCover = try await model.setCover(card, image: image)
                } catch {
                    model.error = error.localizedDescription
                }
            }
        }
        .sheet(isPresented: $toDiscord) {
            DiscordSheet(discord: model.discord, songs: songs ?? [], title: newTitle ?? title)
        }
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
        VStack(alignment: .leading, spacing: 16) {
            Group {
                if let cover = shownCover {
                    Cover(url: cover, corner: 6)
                        .overlay { if changingCover { ProgressView().tint(.white) } }
                        .id(cover)
                } else if card?.id == "LM" {
                    LikedArt().clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
            }
            .frame(width: 232, height: shownCover == nil && card?.id != "LM" ? 0 : 232)
            .shadow(color: .black.opacity(0.45), radius: 28, y: 14)
            .frame(maxWidth: .infinity)
            VStack(alignment: .leading, spacing: 6) {
                Text(newTitle ?? title).font(.title2.bold())
                Text(summary).font(.footnote).foregroundStyle(.secondary)
            }
            HStack(spacing: 22) {
                downloadAll
                if editable {
                    Button { adding = true } label: { Image(systemName: "plus.circle") }.accessibilityLabel("Add songs")
                }
                Menu { options } label: { Image(systemName: "ellipsis").frame(width: 28, height: 40).contentShape(Rectangle()) }
                    .accessibilityLabel("Options")
                Spacer(minLength: 0)
                Button { model.playShuffled(songs ?? [], card: card) } label: { Image(systemName: "shuffle") }
                    .accessibilityLabel("Shuffle")
                Button { model.play(songs ?? [], at: 0, whole: true, card: card) } label: {
                    Image(systemName: "play.fill").font(.title2).frame(width: 54, height: 54)
                }
                .buttonStyle(Solid(fill: .gold, ink: .black))
                .accessibilityLabel("Play")
            }
            .font(.title2)
            .foregroundStyle(.primary)
            .buttonStyle(.borderless)
            .tint(.primary)
            .disabled(songs?.isEmpty ?? true)
        }
        .padding(.top, 8)
        .padding(.bottom, 8)
    }

    @ViewBuilder private var options: some View {
        Button("Play next", systemImage: "text.insert") { model.playNext(songs ?? []) }
        Button("Add to queue", systemImage: "text.append") { model.addToQueue(songs ?? []) }
        if model.link != nil, let songs, songs.count <= 200 {
            Button("Add to playlist…", systemImage: "plus.circle") { model.adding = Adding(songs: songs) }
        }
        Button("Play on Discord", systemImage: "headphones") { toDiscord = true }
        if frozen != nil {
            Button("Get today's songs", systemImage: "arrow.clockwise") { Task { await newSongs() } }
        }
        if let card, store.savedList(card.id) != nil {
            Button("Remove download", systemImage: "trash", role: .destructive) { store.removeList(card.id) }
        }
        if editable, let card {
            Divider()
            Button("Rename", systemImage: "pencil") {
                renaming = ListCard(kind: card.kind, id: card.id, title: newTitle ?? title, subtitle: card.subtitle, cover: card.cover)
            }
            if !PendingEdit.isLocal(card.id) {
                Button("Change picture", systemImage: "photo") { pickingCover = true }
            }
            Button("Delete playlist", systemImage: "trash", role: .destructive) { deleting = card }
        }
    }

    private var summary: String {
        guard let songs else { return subtitle }
        let here = songs.filter(store.isDownloaded).count
        // Without YouTube's own count ("31 tracks"): the songs are counted here.
        let about = subtitle.components(separatedBy: " • ").filter { $0.range(of: #"^[\d.,]+ (songs?|tracks?)$"#, options: .regularExpression) == nil }
        var parts = about.filter { !$0.isEmpty } + ["\(songs.count) songs"]
        if here == songs.count, here > 0 { parts.append("Downloaded") } else if here > 0 { parts.append("\(here) downloaded") }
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
                    Image(systemName: "stop.fill").font(.system(size: 7))
                }
                .frame(width: 28, height: 40)
            } else if done {
                DownloadBadge(size: 24).frame(width: 28, height: 40)
            } else {
                Image(systemName: "arrow.down.circle").frame(width: 28, height: 40)
            }
        }
        // Every song here already, but not kept as a playlist yet: a tap keeps it as one.
        .allowsHitTesting(!done)
        .accessibilityLabel(going > 0 ? "Stop downloading \(going) songs" : done ? "Downloaded" : "Download all")
    }

    /// A mix downloaded here: YouTube Music gives it other songs all the time, so it stays
    /// as it was downloaded till new songs are asked for.
    private var frozen: SavedList? { card.flatMap { $0.changesByItself ? store.savedList($0.id) : nil } }

    /// The mix as YouTube Music has it now, downloaded in place of the one here.
    private func newSongs() async {
        guard let card else { return }
        do {
            let got = try await model.fetch(fetch)
            guard !got.songs.isEmpty else { return }
            list = got
            model.download(list: card, songs: got.songs)
        } catch is CancellationError {
        } catch {
            model.error = error.localizedDescription
        }
    }

    private func load() async {
        if let frozen {
            list = SongList(songs: frozen.songs)
            return
        }
        // Changed here and not yet on the computer: what's kept here is newer.
        if let card, model.waits(card.id), !model.connected || PendingEdit.isLocal(card.id) {
            let kept: [Song] = store.remembered(key) ?? []
            list = SongList(title: list?.title ?? "", songs: kept, owned: true)
            return
        }
        let before = edits
        do {
            let got = try await model.fetch(fetch)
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
