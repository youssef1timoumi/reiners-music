import LinkCore
import SwiftUI

/// Songs on their way into a playlist: which one is picked next.
struct Adding: Identifiable {
    let id = UUID()
    let songs: [Song]
}

extension AppModel {
    /// Playlists are the computer's account's: it's the one that changes them.
    private func editor() throws -> PCClient {
        guard connected, let computer else {
            throw LinkError.refused("Changing playlists needs your computer. Open Reiner's Music on it, on the same Wi-Fi as this iPhone.")
        }
        return computer
    }

    func makePlaylist(_ title: String, songs: [Song] = []) async throws {
        try await editor().makePlaylist(title, songs: songs)
        listsChanged += 1
        added = "Made \(title)"
    }

    /// False when the playlist has some of them already, and none were added.
    func add(_ songs: [Song], to card: ListCard, again: Bool = false) async throws -> Bool {
        guard try await editor().add(songs, to: card.id, again: again) else { return false }
        // Kept downloaded: the new ones come too.
        if let kept = store.savedList(card.id) { download(list: kept.card, songs: kept.songs + songs) }
        listsChanged += 1
        added = songs.count == 1 ? "Added to \(card.title)" : "Added \(songs.count) songs to \(card.title)"
        return true
    }

    func take(_ song: Song, entry: String?, outOf card: ListCard) async throws {
        try await editor().remove(song, entry: entry, from: card.id)
        listsChanged += 1
        added = "Removed from \(card.title)"
    }

    func rename(_ card: ListCard, to title: String) async throws {
        try await editor().rename(card.id, to: title)
        store.renameList(card.id, to: title)
        listsChanged += 1
        added = "Renamed to \(title)"
    }

    /// Gone from the account, and from here; what was downloaded stays in Downloads.
    func delete(_ card: ListCard) async throws {
        try await editor().delete(card.id)
        store.forgetList(card.id)
        listsChanged += 1
        added = "Deleted \(card.title)"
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
    @State private var name = ""

    func body(content: Content) -> some View {
        content.alert("New playlist", isPresented: $asking) {
            TextField("Name", text: $name)
            Button("Create") {
                let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
                name = ""
                if !title.isEmpty { make(title) }
            }
            Button("Cancel", role: .cancel) { name = "" }
        } message: {
            Text("It's private, and shows on your computer too.")
        }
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
                }
                if cards == nil { ProgressView().frame(maxWidth: .infinity) }
            }
            .listStyle(.plain)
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
            if let computer = model.computer, let new = try? await computer.library() {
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
                    ProgressView().frame(maxWidth: .infinity)
                } else if found.isEmpty {
                    Text("Search for a song, then tap + to add it.").font(.footnote).foregroundStyle(.secondary)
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
                            Image(systemName: "checkmark.circle.fill").font(.title2).foregroundStyle(.red)
                                .accessibilityLabel("In the playlist")
                        } else {
                            Button { add(song) } label: { Image(systemName: "plus.circle").font(.title2) }
                                .buttonStyle(.plain)
                                .accessibilityLabel("Add \(song.title)")
                        }
                    }
                }
            }
            .listStyle(.plain)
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
        guard !query.isEmpty, let source = model.source else { return }
        searching = true
        Task {
            do {
                let songs = try await source.search(query)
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
