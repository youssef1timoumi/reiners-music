import LinkCore
import SwiftUI

/// The song's lyrics in the player, in place of the cover. Timed ones follow the song:
/// the line sung stands out and stays in view, and a tap on a line plays from there.
struct LyricsView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var store: SongStore
    let song: Song
    @State private var lyrics: Lyrics?
    @State private var looked = false
    /// The line sung now.
    @State private var now: Int?

    var body: some View {
        Group {
            if let lyrics, lyrics.lines.contains(where: { !$0.text.isEmpty }) {
                lines(lyrics)
            } else if looked {
                ContentUnavailableView {
                    Label("No lyrics", systemImage: "quote.bubble")
                } description: {
                    Text(model.net || model.online ? "None of the lyrics sources has this song." : "You're offline, and this song's lyrics aren't on this iPhone.")
                }
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: song.id) { await load() }
    }

    private func lines(_ lyrics: Lyrics) -> some View {
        ScrollViewReader { scroll in
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 18) {
                    ForEach(Array(lyrics.lines.enumerated()), id: \.offset) { i, line in
                        row(line, at: i, now: now, synced: lyrics.synced == true)
                            .id(i)
                    }
                    if let source = lyrics.source {
                        Text("Lyrics from \(source)").font(.caption).foregroundStyle(.secondary).padding(.top, 8)
                    }
                }
                .padding(.vertical, 40)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .onChange(of: now) { _, line in
                guard let line else { return }
                withAnimation(.easeInOut(duration: 0.4)) { scroll.scrollTo(line, anchor: .center) }
            }
            // Looked at often, drawn again only for another line.
            .task(id: lyrics) {
                now = lyrics.line(at: model.position)
                if let now { scroll.scrollTo(now, anchor: .center) }
                while !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(200))
                    let line = lyrics.line(at: model.position)
                    if line != now { now = line }
                }
            }
        }
        .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.08),
                                     .init(color: .black, location: 0.92), .init(color: .clear, location: 1)],
                             startPoint: .top, endPoint: .bottom))
    }

    @ViewBuilder private func row(_ line: Lyrics.Line, at i: Int, now: Int?, synced: Bool) -> some View {
        let lit = !synced || i == now
        Group {
            if line.gap == true || line.text.isEmpty {
                Image(systemName: "ellipsis").accessibilityLabel("No words")
            } else {
                Text(line.text)
            }
        }
            .font(.title2.bold())
            .foregroundStyle(.white.opacity(lit ? 1 : (now.map { i < $0 } ?? false) ? 0.45 : 0.3))
            .scaleEffect(synced && i == now ? 1.03 : 1, anchor: .leading)
            .animation(.easeOut(duration: 0.25), value: now)
            .contentShape(Rectangle())
            .onTapGesture {
                if synced { model.seek(Double(line.t) / 1000) }
            }
            .accessibilityAddTraits(synced ? .isButton : [])
    }

    private func load() async {
        looked = false
        lyrics = store.lyricsKept(song.id)
        if lyrics == nil, let fresh = try? await model.fetch({ try await $0.lyrics(song) }) {
            guard !Task.isCancelled else { return }
            lyrics = fresh
            if !fresh.lines.isEmpty, !song.id.isEmpty { store.keepLyrics(fresh, for: song.id) }
        }
        looked = true
    }
}
