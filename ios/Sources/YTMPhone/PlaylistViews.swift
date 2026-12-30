import UIKit
import LinkCore
import SwiftUI

/// Songs on their way into a playlist: which one is picked next.
struct Adding: Identifiable {
    let id = UUID()
    let songs: [Song]
}

/// A playlist change made while the computer was off: kept here, and done there once it's back.
enum PendingEdit: Codable, Equatable {
    /// A playlist made here; `id` starts with "local-" till the computer makes it.
    case make(id: String, title: String, songs: [Song])
    case add(list: String, songs: [Song])
    case remove(list: String, song: Song, entry: String?)
    case rename(list: String, title: String)
    /// Its new picture is in `PlaylistCovers`.
    case cover(list: String)
    case delete(list: String)

    var list: String {
        switch self {
        case .make(let id, _, _): return id
        case .add(let list, _), .remove(let list, _, _), .rename(let list, _), .cover(let list), .delete(let list): return list
        }
    }

    static func isLocal(_ id: String) -> Bool { id.hasPrefix("local-") }

    private static let key = "pending playlist edits"

    private static func key(_ id: UUID?) -> String { id.map { "\(key) \($0)" } ?? key }

    /// The changes for the computer in use, or those put away for the one with `id`.
    static func saved(for id: UUID? = nil) -> [PendingEdit] {
        UserDefaults.standard.data(forKey: key(id)).flatMap { try? JSONDecoder().decode([PendingEdit].self, from: $0) } ?? []
    }

    static func save(_ edits: [PendingEdit], for id: UUID? = nil) {
        if edits.isEmpty {
            UserDefaults.standard.removeObject(forKey: key(id))
        } else if let data = try? JSONEncoder().encode(edits) {
            UserDefaults.standard.set(data, forKey: key(id))
        }
    }
}

extension AppModel {
    /// Playlists are the computer's account's: it changes them. With it off, the change is
    /// made here and done there later (`sendEdits`).
    private var editor: PCClient? { connected ? computer : nil }

    private func mayKeep() throws {
        guard link != nil else {
            throw LinkError.refused("Changing playlists needs your computer. Link it in Settings.")
        }
    }

    /// The library as last seen, changed here.
    private func editLibrary(_ change: (inout Library) -> Void) {
        guard var library: Library = store.remembered("library") else { return }
        change(&library)
        store.remember(library, as: "library")
    }

    /// Whether a change to `list` waits for the computer: what's here is newer than what's there.
    func waits(_ list: String) -> Bool {
        PendingEdit.isLocal(list) || pendingEdits.contains { $0.list == list }
    }

    /// For a playlist made here: its edit, changed.
    private func editMade(_ id: String, _ change: (inout String, inout [Song]) -> Void) {
        guard let i = pendingEdits.firstIndex(where: { if case .make(id, _, _) = $0 { return true } else { return false } }),
              case .make(_, var title, var songs) = pendingEdits[i] else { return }
        change(&title, &songs)
        pendingEdits[i] = .make(id: id, title: title, songs: songs)
        let count = songs.count, cover = songs.first?.cover
        editLibrary { library in
            if let at = library.playlists.firstIndex(where: { $0.id == id }) {
                library.playlists[at].subtitle = ownSubtitle(count)
                library.playlists[at].cover = cover
            }
        }
    }

    /// Playlists made here by an older version still say they wait for the computer:
    /// they read like the rest now.
    func tidyOldSubtitles() {
        editLibrary { library in
            for i in library.playlists.indices where library.playlists[i].subtitle == "Waiting for your computer" {
                let songs: [Song] = store.remembered("playlist-\(library.playlists[i].id)") ?? []
                library.playlists[i].subtitle = ownSubtitle(songs.count)
            }
        }
    }

    /// As the account's own playlists are shown: "Reiner • 14 tracks".
    private func ownSubtitle(_ count: Int) -> String {
        let name = profileName.isEmpty ? (account?.name ?? "") : profileName
        let tracks = count == 1 ? "1 track" : "\(count) tracks"
        return name.isEmpty ? tracks : "\(name) • \(tracks)"
    }

    func makePlaylist(_ title: String, songs: [Song] = []) async throws {
        if let pc = editor {
            try await pc.makePlaylist(title, songs: songs)
            added = "Made \(title)"
        } else {
            try mayKeep()
            let id = "local-" + UUID().uuidString
            store.remember(songs, as: "playlist-\(id)")
            editLibrary { $0.playlists.insert(ListCard(kind: "playlist", id: id, title: title, subtitle: ownSubtitle(songs.count), cover: songs.first?.cover), at: 0) }
            pendingEdits.append(.make(id: id, title: title, songs: songs))
            added = "Made \(title)"
        }
        listsChanged += 1
    }

    /// False when the playlist has some of them already, and none were added.
    func add(_ songs: [Song], to card: ListCard, again: Bool = false) async throws -> Bool {
        if let pc = editor {
            guard try await pc.add(songs, to: card.id, again: again) else { return false }
        } else {
            try mayKeep()
            let key = "\(card.kind)-\(card.id)"
            let there: [Song] = store.savedList(card.id)?.songs ?? store.remembered(key) ?? []
            let ids = Set(there.map(\.id))
            if !again, songs.contains(where: { ids.contains($0.id) }) { return false }
            store.remember(there + songs, as: key)
            if PendingEdit.isLocal(card.id) {
                editMade(card.id) { _, list in list += songs }
            } else {
                pendingEdits.append(.add(list: card.id, songs: songs))
            }
        }
        // Kept downloaded: the new ones come too.
        if let kept = store.savedList(card.id) { download(list: kept.card, songs: kept.songs + songs) }
        listsChanged += 1
        added = songs.count == 1 ? "Added to \(card.title)" : "Added \(songs.count) songs to \(card.title)"
        return true
    }

    func take(_ song: Song, entry: String?, outOf card: ListCard) async throws {
        if let pc = editor {
            try await pc.remove(song, entry: entry, from: card.id)
        } else {
            try mayKeep()
            if PendingEdit.isLocal(card.id) {
                editMade(card.id) { _, list in
                    if let i = list.firstIndex(where: { $0.id == song.id }) { list.remove(at: i) }
                }
            } else {
                pendingEdits.append(.remove(list: card.id, song: song, entry: entry))
            }
        }
        listsChanged += 1
        added = "Removed from \(card.title)"
    }

    func rename(_ card: ListCard, to title: String) async throws {
        if let pc = editor {
            try await pc.rename(card.id, to: title)
        } else {
            try mayKeep()
            editLibrary { library in
                if let i = library.playlists.firstIndex(where: { $0.id == card.id }) { library.playlists[i].title = title }
            }
            if PendingEdit.isLocal(card.id) {
                editMade(card.id) { name, _ in name = title }
            } else {
                pendingEdits.append(.rename(list: card.id, title: title))
            }
        }
        store.renameList(card.id, to: title)
        listsChanged += 1
        added = "Renamed to \(title)"
    }

    /// A new picture, shown here at once. YouTube Music takes a moment to show it: till its
    /// cover changes, this one stands in (`PlaylistCovers.apply`).
    func setCover(_ card: ListCard, image: UIImage) async throws -> String {
        guard let jpeg = squareJPEG(image, side: 1000) else { throw LinkError.refused("That picture can't be used.") }
        if let pc = editor {
            try await pc.setCover(card.id, jpeg: jpeg)
        } else {
            try mayKeep()
            pendingEdits.removeAll { $0 == .cover(list: card.id) }
            pendingEdits.append(.cover(list: card.id))
        }
        let shown = PlaylistCovers.keep(jpeg, for: card.id, was: card.cover)
        editLibrary { library in
            if let i = library.playlists.firstIndex(where: { $0.id == card.id }) { library.playlists[i].cover = shown }
        }
        listsChanged += 1
        added = "Changed the picture"
        return shown
    }

    /// Gone from the account, and from here; what was downloaded stays in Downloads.
    func delete(_ card: ListCard) async throws {
        if let pc = editor {
            try await pc.delete(card.id)
        } else {
            try mayKeep()
            editLibrary { $0.playlists.removeAll { $0.id == card.id } }
            // What was waiting for it doesn't matter now.
            pendingEdits.removeAll { $0.list == card.id }
            if !PendingEdit.isLocal(card.id) { pendingEdits.append(.delete(list: card.id)) }
        }
        store.forgetList(card.id)
        listsChanged += 1
        added = "Deleted \(card.title)"
    }

    /// Does on the computer, in order, what was changed here while it was off.
    func sendEdits() async {
        guard !sendingEdits, connected, let computer, let id = computers.current?.id, !pendingEdits.isEmpty else { return }
        sendingEdits = true
        defer { sendingEdits = false }
        var done = 0
        while let edit = pendingEdits.first {
            do {
                switch edit {
                case .make(_, let title, let songs): try await computer.makePlaylist(title, songs: songs)
                case .add(let list, let songs): _ = try await computer.add(songs, to: list, again: true)
                case .remove(let list, let song, let entry): try await computer.remove(song, entry: entry, from: list)
                case .rename(let list, let title): try await computer.rename(list, to: title)
                case .cover(let list):
                    if let jpeg = PlaylistCovers.picture(for: list) { try await computer.setCover(list, jpeg: jpeg) }
                case .delete(let list): try await computer.delete(list)
                }
                done += 1
            } catch LinkError.refused {
                // The computer said no (the playlist went meanwhile): nothing to try again.
            } catch {
                break  // Out of reach again: the rest wait.
            }
            guard computers.current?.id == id else {
                // Another computer is used now: this one's changes were put away with it.
                var left = PendingEdit.saved(for: id)
                if left.first == edit { left.removeFirst() }
                PendingEdit.save(left, for: id)
                break
            }
            if pendingEdits.first == edit { pendingEdits.removeFirst() }
        }
        if done > 0 { listsChanged += 1 }
    }
}

extension View {
    /// The playlist picker, on whichever screen is in front.
    func addsToPlaylists(_ model: AppModel, shown: Bool) -> some View {
        sheet(item: Binding(get: { shown ? model.adding : nil }, set: { if shown { model.adding = $0 } })) { AddToPlaylist(songs: $0.songs) }
    }

    /// Asks for a new playlist's name.
    func namesPlaylist(_ asking: Binding<Bool>, make: @escaping (String) -> Void) -> some View {
        modifier(NamePlaylist(asking: asking, make: make))
    }

    fileprivate func failure(_ text: Binding<String?>) -> some View {
        alert("Something went wrong", isPresented: Binding(get: { text.wrappedValue != nil }, set: { if !$0 { text.wrappedValue = nil } })) {
            Button("OK") {}
        } message: {
            Text(text.wrappedValue ?? "")
        }
    }
}

extension View {
    /// Asks for `card`'s new name, or whether to delete it, and does it.
    func editsPlaylist(renaming: Binding<ListCard?>, deleting: Binding<ListCard?>, renamed: @escaping (String) -> Void = { _ in }, deleted: @escaping () -> Void = {}) -> some View {
        modifier(EditPlaylist(renaming: renaming, deleting: deleting, renamed: renamed, deleted: deleted))
    }
}

private struct EditPlaylist: ViewModifier {
    @EnvironmentObject var model: AppModel
    @Binding var renaming: ListCard?
    @Binding var deleting: ListCard?
    let renamed: (String) -> Void
    let deleted: () -> Void
    @State private var name = ""

    func body(content: Content) -> some View {
        content
            .onChange(of: renaming) { _, card in if let card { name = card.title } }
            .alert("Rename playlist", isPresented: shown($renaming), presenting: renaming) { card in
                TextField("Name", text: $name)
                Button("Save") {
                    let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !title.isEmpty, title != card.title else { return }
                    run { try await model.rename(card, to: title); renamed(title) }
                }
                Button("Cancel", role: .cancel) {}
            }
            .alert("Delete \(deleting?.title ?? "playlist")?", isPresented: shown($deleting), presenting: deleting) { card in
                Button("Delete", role: .destructive) { run { try await model.delete(card); deleted() } }
                Button("Cancel", role: .cancel) {}
            } message: { _ in
                Text("It goes from your YouTube Music account and your computer too, and can't be undone. Songs you downloaded stay on this iPhone.")
            }
    }

    private func shown(_ card: Binding<ListCard?>) -> Binding<Bool> {
        Binding(get: { card.wrappedValue != nil }, set: { if !$0 { card.wrappedValue = nil } })
    }

    private func run(_ what: @escaping @MainActor () async throws -> Void) {
        Task {
            do { try await what() } catch { model.error = error.localizedDescription }
        }
    }
}

private struct NamePlaylist: ViewModifier {
    @Binding var asking: Bool
    let make: (String) -> Void

    func body(content: Content) -> some View {
        content.sheet(isPresented: $asking) {
            NewPlaylistSheet(make: make)
                .presentationDetents([.medium])
                .presentationDragIndicator(.visible)
                .presentationBackground(Color.sheet)
        }
    }
}

/// A new playlist's name: a big field under its cover-to-be, as the music apps do it.
private struct NewPlaylistSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let make: (String) -> Void
    @State private var name = ""
    @FocusState private var typing: Bool

    private var title: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            VStack(spacing: 22) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.white.opacity(0.08))
                    Image(systemName: "music.note")
                        .font(.system(size: 40, weight: .medium))
                        .foregroundStyle(.white.opacity(0.4))
                }
                .frame(width: 120, height: 120)

                TextField("Playlist name", text: $name)
                    .font(.title2.weight(.bold))
                    .multilineTextAlignment(.center)
                    .focused($typing)
                    .submitLabel(.done)
                    .onSubmit(create)
                    .padding(.vertical, 12)
                    .overlay(alignment: .bottom) {
                        Rectangle().fill(typing ? Color.gold : Color.white.opacity(0.15)).frame(height: 2)
                            .animation(.easeOut(duration: 0.2), value: typing)
                    }
                    .padding(.horizontal, 32)

                Label("Private · on your computer too", systemImage: "lock.fill")
                    .font(.footnote)
                    .foregroundStyle(.secondary)

                Spacer(minLength: 0)
            }
            .padding(.top, 8)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.foregroundStyle(.secondary)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Create", action: create)
                        .fontWeight(.semibold)
                        .foregroundStyle(title.isEmpty ? Color.secondary : Color.gold)
                        .disabled(title.isEmpty)
                }
            }
            .navigationTitle("New playlist")
            .navigationBarTitleDisplayMode(.inline)
        }
        .onAppear { typing = true }
    }

    private func create() {
        guard !title.isEmpty else { return }
        let made = title
        dismiss()
        make(made)
    }
}

/// Which of your playlists these songs go in, or a new one.
struct AddToPlaylist: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var store: SongStore
    @Environment(\.dismiss) private var dismiss
    let songs: [Song]
    @State private var cards: [ListCard]?
    @State private var filter = ""
    @State private var naming = false
    @State private var busy = false
    @State private var failed: String?
    /// The playlist that has them already: added again only on a yes.
    @State private var twice: ListCard?

    private var shown: [ListCard] {
        let text = filter.trimmingCharacters(in: .whitespaces)
        return (cards ?? []).filter { text.isEmpty || $0.title.localizedCaseInsensitiveContains(text) }
    }

    var body: some View {
        NavigationStack {
            List {
                Button { naming = true } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "plus").font(.title3.weight(.semibold))
                            .frame(width: 48, height: 48)
                            .background(Color.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        Text("New playlist").fontWeight(.semibold)
                    }
                }
                .buttonStyle(.plain)
                .songRow()
                ForEach(shown) { card in
                    Button { add(to: card) } label: {
                        HStack(spacing: 12) {
                            Cover(url: card.cover, size: 48)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(card.title).lineLimit(1)
                                if !card.subtitle.isEmpty {
                                    Text(card.subtitle).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                                }
                            }
                            Spacer(minLength: 0)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .songRow()
                }
                if cards == nil { ProgressView().frame(maxWidth: .infinity).songRow() }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background(Color.sheet.ignoresSafeArea())
            .disabled(busy)
            .overlay { if busy { ProgressView().controlSize(.large) } }
            .searchable(text: $filter, prompt: "Find a playlist")
            .navigationTitle(songs.count == 1 ? "Add to playlist" : "Add \(songs.count) songs")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Cancel") { dismiss() } }
            .namesPlaylist($naming) { title in
                run { try await model.makePlaylist(title, songs: songs); return true }
            }
            .confirmationDialog("Already in \(twice?.title ?? "")", isPresented: Binding(get: { twice != nil }, set: { if !$0 { twice = nil } }), titleVisibility: .visible, presenting: twice) { card in
                Button("Add anyway") { run { try await model.add(songs, to: card, again: true) } }
            } message: { _ in
                Text(songs.count == 1 ? "This song is in the playlist already." : "Some of these songs are in the playlist already.")
            }
            .failure($failed)
        }
        .task {
            let library: Library? = store.remembered("library")
            cards = library.map { $0.playlists.filter(\.isOwnPlaylist) }
            if let computer = model.computer, let new = try? await computer.library(), model.computer === computer {
                cards = new.playlists.filter(\.isOwnPlaylist)
                store.remember(new, as: "library")
            } else if cards == nil {
                cards = []
            }
        }
    }

    private func add(to card: ListCard) {
        run {
            let done = try await model.add(songs, to: card)
            if !done { twice = card }
            return done
        }
    }

    /// Closes once it's done.
    private func run(_ what: @escaping @MainActor () async throws -> Bool) {
        guard !busy else { return }
        busy = true
        Task {
            defer { busy = false }
            do {
                if try await what() { dismiss() }
            } catch {
                failed = error.localizedDescription
            }
        }
    }
}

/// Search, with a plus on each song: straight into the playlist this was opened from.
struct AddSongs: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let card: ListCard
    /// Songs the playlist has.
    @State var there: Set<String>
    @State private var text = ""
    @State private var found: [Song] = []
    @State private var searching = false
    @State private var going: Set<String> = []
    @State private var failed: String?

    var body: some View {
        NavigationStack {
            List {
                if searching {
                    ProgressView().frame(maxWidth: .infinity).songRow()
                } else if found.isEmpty {
                    Text("Search for a song, then tap + to add it.").font(.footnote).foregroundStyle(.secondary).songRow()
                }
                ForEach(Array(found.enumerated()), id: \.offset) { _, song in
                    HStack(spacing: 12) {
                        Cover(url: song.cover, size: 48)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(song.title).lineLimit(1)
                            Text(song.artist).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer(minLength: 0)
                        if going.contains(song.id) {
                            ProgressView()
                        } else if there.contains(song.id) {
                            Image(systemName: "checkmark.circle.fill").font(.title2).foregroundStyle(.gold)
                                .accessibilityLabel("In the playlist")
                        } else {
                            Button { add(song) } label: { Image(systemName: "plus.circle").font(.title2) }
                                .buttonStyle(.plain)
                                .accessibilityLabel("Add \(song.title)")
                        }
                    }
                    .songRow()
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background(Color.sheet.ignoresSafeArea())
            .searchable(text: $text, placement: .navigationBarDrawer(displayMode: .always), prompt: "Songs, artists")
            .onSubmit(of: .search) { search() }
            .navigationTitle("Add to \(card.title)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() } }
            .failure($failed)
        }
    }

    private func search() {
        let query = text.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return }
        searching = true
        Task {
            do {
                let songs = try await model.fetch { try await $0.search(query) }
                if query == text.trimmingCharacters(in: .whitespaces) { found = songs }
            } catch {
                failed = error.localizedDescription
            }
            searching = false
        }
    }

    private func add(_ song: Song) {
        going.insert(song.id)
        Task {
            do {
                // There already, though not listed here: ticked just the same.
                _ = try await model.add([song], to: card)
                there.insert(song.id)
            } catch {
                failed = error.localizedDescription
            }
            going.remove(song.id)
        }
    }
}

/// Pictures given to playlists here, kept till YouTube Music shows them: each with the
/// cover the playlist had before, so it's known once the new one is there.
enum PlaylistCovers {
    private static let key = "playlist covers"
    private static var folder: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("playlist-covers", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// Playlist id: [the file's name, the cover before].
    private static var saved: [String: [String]] {
        get { UserDefaults.standard.dictionary(forKey: key) as? [String: [String]] ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: key) }
    }

    /// Kept, and its address to show it by. A new name each time, so nothing shows the last one.
    static func keep(_ jpeg: Data, for list: String, was: String?) -> String {
        drop(list)
        let name = "\(list.filter { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" })-\(Int(Date().timeIntervalSince1970)).jpg"
        let file = folder.appendingPathComponent(name)
        try? jpeg.write(to: file, options: .atomic)
        saved[list] = [name, was ?? saved[list]?[1] ?? ""]
        return file.absoluteString
    }

    static func picture(for list: String) -> Data? {
        saved[list].flatMap { try? Data(contentsOf: folder.appendingPathComponent($0[0])) }
    }

    private static func drop(_ list: String) {
        if let name = saved[list]?[0] { try? FileManager.default.removeItem(at: folder.appendingPathComponent(name)) }
        saved[list] = nil
    }

    /// The library as the computer sent it, with the pictures given here where YouTube Music
    /// still shows the old cover; one whose cover changed there doesn't need it anymore.
    static func apply(to library: inout Library) {
        let all = saved
        guard !all.isEmpty else { return }
        for i in library.playlists.indices {
            let id = library.playlists[i].id
            guard let entry = all[id] else { continue }
            if (library.playlists[i].cover ?? "") == entry[1] {
                library.playlists[i].cover = folder.appendingPathComponent(entry[0]).absoluteString
            } else {
                drop(id)
            }
        }
    }

    /// What to show for `list` in place of `cover`.
    static func shown(_ list: String?, _ cover: String?) -> String? {
        guard let list, let entry = saved[list], (cover ?? "") == entry[1] || cover?.hasPrefix("file:") == true else { return cover }
        return folder.appendingPathComponent(entry[0]).absoluteString
    }
}
