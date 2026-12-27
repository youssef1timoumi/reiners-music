import LinkCore
import SwiftUI

struct SearchView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var store: SongStore
    @AppStorage("recent searches") private var recentText = ""
    @State private var text = ""
    @State private var songs: [Song] = []
    /// What the songs shown were found for.
    @State private var searched = ""
    @State private var searching = false
    @State private var failed: String?
    @State private var typing: Task<Void, Never>?
    @State private var asking: Task<Void, Never>?
    @FocusState private var focused: Bool
    /// What was found for each query this time: going back to one shows it at once.
    @State private var found: [String: [Song]] = [:]
    /// A cover for each kind of music, found once and kept.
    @State private var covers: [String: String] = [:]

    private var recent: [String] { recentText.split(separator: "\n").map(String.init) }
    private var query: String { text.trimmingCharacters(in: .whitespaces) }

    var body: some View {
        List {
            if !songs.isEmpty {
                ForEach(Array(songs.enumerated()), id: \.offset) { i, song in
                    SongRow(song: song) {
                        keep(searched)
                        model.play(songs, at: i)
                    }
                    .songRow()
                }
            } else if searching {
                ProgressView().frame(maxWidth: .infinity).padding(.top, 60).songRow()
            } else if let failed {
                VStack(spacing: 14) {
                    Text(failed).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    Button("Try again") { search(query) }.font(.subheadline.weight(.semibold))
                }
                .frame(maxWidth: .infinity).padding(.top, 60).songRow()
            } else if !searched.isEmpty {
                ContentUnavailableView.search(text: searched).songRow()
            } else if focused, !recent.isEmpty {
                recents
            } else {
                browse
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .scrollDismissesKeyboard(.immediately)
        .clearOfPlayer()
        .safeAreaInset(edge: .top, spacing: 0) {
            VStack(spacing: 12) {
                if !focused { PageHeader(title: "Search") }
                HStack(spacing: 14) {
                    SearchField(text: $text, prompt: "What do you want to play?", bright: true, focus: $focused) {
                        keep(query)
                        search(query)
                    }
                    if focused {
                        Button("Cancel") { focused = false; text = "" }.font(.subheadline).foregroundStyle(.primary)
                    }
                }
                .padding(.horizontal, 16)
            }
            .padding(.top, focused ? 8 : 0)
            .padding(.bottom, 10)
            .pageBackground()
            .animation(.snappy(duration: 0.2), value: focused)
        }
        .pageBackground()
        .toolbar(.hidden, for: .navigationBar)
        .navigationTitle("Search")
        // Results come as you type, a moment after you stop.
        .onChange(of: text) {
            typing?.cancel()
            failed = nil
            let query = query
            guard query.count >= 2 else {
                if query.isEmpty { asking?.cancel(); songs = []; searched = ""; searching = false }
                return
            }
            typing = Task {
                try? await Task.sleep(for: .milliseconds(250))
                if !Task.isCancelled { search(query) }
            }
        }
        .task { await findCovers() }
    }

    @ViewBuilder private var recents: some View {
        HStack {
            Text("Recent searches").font(.headline)
            Spacer()
            Button("Clear") { recentText = "" }.font(.footnote.weight(.semibold)).foregroundStyle(.secondary).buttonStyle(.borderless)
        }
        .songRow()
        ForEach(recent, id: \.self) { query in
            HStack(spacing: 14) {
                Image(systemName: "clock").foregroundStyle(.secondary).frame(width: 24)
                Text(query).lineLimit(1)
                Spacer(minLength: 0)
                Button { recentText = recent.filter { $0 != query }.joined(separator: "\n") } label: {
                    Image(systemName: "xmark").font(.footnote.weight(.semibold)).foregroundStyle(.secondary).frame(width: 36, height: 36)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Remove \(query)")
            }
            .contentShape(Rectangle())
            .onTapGesture {
                focused = false
                text = query
                keep(query)
            }
            .songRow()
        }
    }

    @ViewBuilder private var browse: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Browse all").font(.headline)
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                ForEach(Mood.all) { mood in
                    Button { text = mood.query } label: { MoodTile(mood: mood, cover: covers[mood.name]) }
                        .buttonStyle(.plain)
                }
            }
        }
        .listRowSeparator(.hidden)
        .listRowBackground(Color.clear)
        .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
    }

    private func keep(_ query: String) {
        guard !query.isEmpty, !Mood.all.contains(where: { $0.query == query }) else { return }
        recentText = ([query] + recent.filter { $0 != query }).prefix(10).joined(separator: "\n")
    }

    private func search(_ query: String) {
        guard !query.isEmpty else { return }
        asking?.cancel()
        failed = nil
        if let known = found[query.lowercased()] {
            songs = known
            searched = query
            searching = false
            return
        }
        searching = true
        asking = Task {
            do {
                let answer = try await model.fetch { try await $0.search(query) }
                guard !Task.isCancelled else { return }
                found[query.lowercased()] = answer
                songs = answer
                searched = query
            } catch {
                guard !Task.isCancelled else { return }
                songs = []
                failed = error.localizedDescription
            }
            searching = false
        }
    }

    /// A real cover on each tile: from that music's first songs, asked once and remembered.
    private func findCovers() async {
        if covers.isEmpty { covers = store.remembered("mood covers") ?? [:] }
        for mood in Mood.all where covers[mood.name] == nil {
            guard !Task.isCancelled, let songs = try? await model.phone.search(mood.query) else { return }
            found[mood.query] = songs
            covers[mood.name] = songs.lazy.compactMap(\.cover).first { !covers.values.contains($0) }
            store.remember(covers, as: "mood covers")
        }
    }
}

/// A kind of music to search for, as the big apps' Browse tiles.
struct Mood: Identifiable {
    let name: String
    let query: String
    let color: Color
    var id: String { name }

    static let all: [Mood] = [
        Mood(name: "Hits", query: "top hits", color: Color(red: 0.86, green: 0.08, blue: 0.24)),
        Mood(name: "Rap", query: "rap hits", color: Color(red: 0.73, green: 0.36, blue: 0.03)),
        Mood(name: "Arabic", query: "arabic hits", color: Color(red: 0.0, green: 0.39, blue: 0.31)),
        Mood(name: "Chill", query: "chill vibes", color: Color(red: 0.12, green: 0.2, blue: 0.39)),
        Mood(name: "Workout", query: "workout music", color: Color(red: 0.47, green: 0.47, blue: 0.47)),
        Mood(name: "Party", query: "party hits", color: Color(red: 0.69, green: 0.16, blue: 0.59)),
        Mood(name: "Focus", query: "focus music", color: Color(red: 0.31, green: 0.22, blue: 0.46)),
        Mood(name: "Latin", query: "reggaeton hits", color: Color(red: 0.88, green: 0.2, blue: 0.0)),
        Mood(name: "Lo-fi", query: "lofi beats", color: Color(red: 0.28, green: 0.49, blue: 0.58)),
        Mood(name: "Throwback", query: "2000s hits", color: Color(red: 0.55, green: 0.1, blue: 0.2)),
    ]
}

struct MoodTile: View {
    let mood: Mood
    var cover: String?

    var body: some View {
        mood.color
            .overlay(alignment: .bottomTrailing) {
                if let cover {
                    Cover(url: cover, size: 66, corner: 4)
                        .rotationEffect(.degrees(24))
                        .shadow(color: .black.opacity(0.35), radius: 6, y: 2)
                        .offset(x: 16, y: 8)
                }
            }
            .overlay(alignment: .topLeading) {
                Text(mood.name).font(.callout.weight(.bold)).foregroundStyle(.white).padding(12)
            }
            .frame(height: 98)
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .contentShape(Rectangle())
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(mood.name)
    }
}
