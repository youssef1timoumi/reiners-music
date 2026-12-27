import LinkCore
import SwiftUI

struct DownloadsView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var store: SongStore
    @State private var searching = false
    @State private var filter = ""
    @FocusState private var typing: Bool
    @State private var clearing = false
    @State private var removing: SavedList?

    private var asked: String { filter.trimmingCharacters(in: .whitespaces) }
    private var shown: [Song] {
        guard !asked.isEmpty else { return store.downloaded }
        return store.downloaded.filter { $0.title.localizedStandardContains(asked) || $0.artist.localizedStandardContains(asked) }
    }

    private var busy: Int { Set(store.waiting.map(\.id)).union(store.downloading).count }

    var body: some View {
        List {
            Group {
                if asked.isEmpty {
                    if busy > 0 { downloading }
                    resync
                    if !store.lists.isEmpty { playlists }
                }
                if !store.downloaded.isEmpty { top }
            }
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
            SongRows(songs: shown, marked: false)
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .scrollDismissesKeyboard(.immediately)
        .overlay {
            if store.downloaded.isEmpty, busy == 0 {
                ContentUnavailableView {
                    Label("No downloads yet", systemImage: "arrow.down.circle")
                } description: {
                    Text("Hold a song and tap Download, or use the arrow on a playlist or album. It plays with no connection and your computer off.")
                } actions: {
                    Button("Find music") { model.tab = .search }.fontWeight(.semibold)
                }
            } else if !asked.isEmpty, shown.isEmpty {
                ContentUnavailableView.search(text: asked)
            }
        }
        .clearOfPlayer()
        .safeAreaInset(edge: .top, spacing: 0) {
            VStack(spacing: 10) {
                PageHeader(title: "Downloads") {
                    if !store.downloaded.isEmpty {
                        Button { withAnimation(.snappy(duration: 0.2)) { searching.toggle() }; filter = ""; typing = searching } label: { Image(systemName: "magnifyingglass") }
                            .accessibilityLabel("Find in downloads")
                        Menu {
                            Button("Check and fix downloads", systemImage: "arrow.triangle.2.circlepath") { Task { await model.resync() } }
                                .disabled(store.resyncing != nil)
                            Button("Remove all downloads", systemImage: "trash", role: .destructive) { clearing = true }
                        } label: {
                            Image(systemName: "ellipsis").frame(width: 28, height: 40).contentShape(Rectangle())
                        }
                        .accessibilityLabel("Options")
                    }
                }
                if searching { SearchField(text: $filter, prompt: "Find in downloads", focus: $typing).padding(.horizontal, 16) }
            }
            .padding(.bottom, 8)
            .pageBackground()
        }
        .pageBackground()
        .toolbar(.hidden, for: .navigationBar)
        .navigationTitle("Downloads")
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
            Text("Every song leaves this iPhone. You can download them again.")
        }
    }

    private var downloading: some View {
        HStack(spacing: 12) {
            ProgressView()
            Text(busy == 1 ? "Downloading 1 song" : "Downloading \(busy) songs").font(.subheadline.weight(.medium))
            Spacer()
            Button("Stop") { store.cancelWaiting() }.font(.subheadline.weight(.semibold)).buttonStyle(.borderless)
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.card))
    }

    @ViewBuilder private var resync: some View {
        if let (done, of) = store.resyncing {
            VStack(alignment: .leading, spacing: 8) {
                Text("Checking \(done) of \(of)").font(.footnote).foregroundStyle(.secondary)
                ProgressView(value: Double(done), total: Double(max(of, 1)))
            }
        } else if let said = store.resynced {
            Label(said, systemImage: "checkmark.circle").font(.footnote).foregroundStyle(.secondary)
        }
    }

    private var playlists: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Playlists and albums").font(.title3.bold())
                .padding(.leading, 16)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 14) {
                    ForEach(store.lists) { list in
                        NavigationLink { ListPage(card: list.card) } label: { ListTile(card: list.card).frame(width: 128) }
                            .buttonStyle(.plain)
                            .contextMenu { Button("Remove download", systemImage: "trash", role: .destructive) { removing = list } }
                    }
                }
                .padding(.horizontal, 16)
            }
        }
        .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 12, trailing: 0))
    }

    /// How much is here, and playing it.
    private var top: some View {
        HStack(spacing: 20) {
            VStack(alignment: .leading, spacing: 3) {
                Text(asked.isEmpty ? "Songs" : "Found").font(.title3.bold())
                Text(summary).font(.footnote).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            Button { model.playShuffled(shown) } label: { Image(systemName: "shuffle").font(.title2) }
                .buttonStyle(.borderless).tint(.primary)
                .accessibilityLabel("Shuffle")
            Button { model.play(shown, at: 0, whole: true) } label: { Image(systemName: "play.fill").font(.title3).frame(width: 48, height: 48) }
                .buttonStyle(Solid(fill: .gold, ink: .black))
                .accessibilityLabel("Play")
        }
        .disabled(shown.isEmpty)
    }

    private var summary: String {
        if !asked.isEmpty { return shown.count == 1 ? "1 song" : "\(shown.count) songs" }
        let size = ByteCountFormatter.string(fromByteCount: store.used, countStyle: .file)
        return "\(store.downloaded.count) songs · \(size)"
    }
}
