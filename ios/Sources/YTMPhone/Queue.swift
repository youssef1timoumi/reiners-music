import LinkCore
import SwiftUI

/// What plays, what's next, and what has played: this iPhone's queue, to change as you like,
/// or the computer's as it is there.
struct QueueView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var player: Player
    @EnvironmentObject var jam: JamModel
    @State private var kind = Kind.next
    @State private var clearing = false

    enum Kind: String, CaseIterable { case next = "Up next", played = "Played" }

    /// A song and its place in the queue. The same song can be in it twice.
    private struct Item: Identifiable {
        let id: String
        let place: Int
        let song: Song
    }

    private var queue: [Song] { model.shownQueue }
    /// The first song that's still to come.
    private var after: Int { model.shownIndex.map { min($0 + 1, queue.count) } ?? 0 }

    private var items: [Item] {
        var times: [String: Int] = [:]
        return (kind == .next ? after ..< queue.count : 0 ..< max(after - 1, 0)).map { place in
            let song = queue[place]
            times[song.id, default: 0] += 1
            return Item(id: "\(song.id) \(times[song.id]!)", place: place, song: song)
        }
    }

    var body: some View {
        let items = items
        VStack(spacing: 0) {
            SheetBar(title: "Queue", about: model.output == .computer ? "On \(model.computerName)" : jam.active ? "Shared with the jam" : nil)
            List {
                Group {
                    if let song = model.current { NowCard(song: song) }
                    if model.queueEditable, !jam.active { modes }
                    header(items)
                }
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 6, leading: 20, bottom: 6, trailing: 20))
                if items.isEmpty {
                    empty
                } else {
                    ForEach(items) { item in row(item) }
                        .onMove(perform: model.queueEditable && kind == .next ? { model.moveUpNext(from: $0, to: $1) } : nil)
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .environment(\.defaultMinListRowHeight, 0)
        }
        .background(Color.sheet.ignoresSafeArea())
        .presentationBackground(Color.sheet)
        .presentationDragIndicator(.visible)
        .confirmationDialog("Clear what's next?", isPresented: $clearing, titleVisibility: .visible) {
            Button("Clear \(songs(queue.count - after))", role: .destructive) { withAnimation { model.clearUpNext() } }
        } message: {
            Text("The song playing goes on.")
        }
        .toasts()
        .problems()
    }

    // MARK: Parts

    private var modes: some View {
        HStack(spacing: 10) {
            mode("shuffle", "Shuffle", $model.shuffle)
            mode("repeat.1", "Repeat song", $model.repeatOne)
        }
    }

    private func mode(_ icon: String, _ name: String, _ on: Binding<Bool>) -> some View {
        Button { on.wrappedValue.toggle() } label: {
            HStack(spacing: 8) {
                Image(systemName: icon).font(.system(size: 14, weight: .bold))
                Text(name).font(.footnote.weight(.semibold))
            }
            .frame(maxWidth: .infinity).frame(height: 40)
        }
        .buttonStyle(Solid(fill: on.wrappedValue ? .gold : .white.opacity(0.09), ink: on.wrappedValue ? .black : .white))
        .sensoryFeedback(.selection, trigger: on.wrappedValue)
        .accessibilityAddTraits(on.wrappedValue ? .isSelected : [])
    }

    private func header(_ items: [Item]) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 20) {
            ForEach(Kind.allCases, id: \.self) { one in
                Button { withAnimation(.snappy(duration: 0.2)) { kind = one } } label: {
                    Text(one.rawValue).font(.title3.bold()).foregroundStyle(kind == one ? .white : .white.opacity(0.35))
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(kind == one ? .isSelected : [])
            }
            Spacer(minLength: 0)
            if kind == .next, model.queueEditable, !items.isEmpty {
                Button("Clear") { clearing = true }
                    .font(.footnote.weight(.semibold)).foregroundStyle(.secondary).buttonStyle(.plain)
            }
        }
        .padding(.top, 14)
        .overlay(alignment: .bottomLeading) {
            if !items.isEmpty { Text(length(items)).font(.caption).foregroundStyle(.secondary).offset(y: 18) }
        }
        .padding(.bottom, 20)
    }

    private var empty: some View {
        VStack(spacing: 6) {
            Text(kind == .next ? "Nothing up next" : "Nothing played yet").font(.headline)
            Text(kind == .next ? "Swipe a song to the right, or tap its three dots, to add it here." : "Songs move here as they finish.")
                .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 48).padding(.horizontal, 32)
        .listRowSeparator(.hidden)
        .listRowBackground(Color.clear)
    }

    private func row(_ item: Item) -> some View {
        let movable = model.queueEditable && kind == .next
        return Button { model.jump(item.place) } label: {
            HStack(spacing: 12) {
                Cover(url: item.song.cover, songID: item.song.id, size: 46, corner: 4)
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.song.title).font(.callout).lineLimit(1)
                    Text(about(item.song)).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
                if movable {
                    Image(systemName: "line.3.horizontal").font(.body).foregroundStyle(.white.opacity(0.3)).frame(width: 32, height: 44)
                        .accessibilityHidden(true)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(kind == .played ? 0.6 : 1)
        .listRowSeparator(.hidden)
        .listRowBackground(Color.clear)
        .listRowInsets(EdgeInsets(top: 5, leading: 20, bottom: 5, trailing: 14))
        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
            if movable {
                Button(role: .destructive) { model.removeUpNext(at: [item.place - after]) } label: { Label("Remove", systemImage: "minus.circle") }
            }
        }
        .swipeActions(edge: .leading, allowsFullSwipe: true) {
            if movable, item.place > after {
                Button { withAnimation { model.moveUpNext(from: [item.place - after], to: 0) } } label: { Label("Play next", systemImage: "text.insert") }.tint(.orange)
            }
        }
        .accessibilityHint(movable ? "Hold and drag to move it" : "")
    }

    private func about(_ song: Song) -> String {
        guard jam.active, let name = jam.by[song.id] else { return song.artist }
        return "\(song.artist) · from \(name)"
    }

    private func songs(_ count: Int) -> String { count == 1 ? "1 song" : "\(count) songs" }

    /// "493 songs · 27 hr 40 min": the time only when most songs say theirs.
    private func length(_ items: [Item]) -> String {
        let known = items.compactMap(\.song.duration)
        guard known.count * 10 >= items.count * 9 else { return songs(items.count) }
        let minutes = known.reduce(0, +) / 60
        return "\(songs(items.count)) · " + (minutes >= 60 ? "\(minutes / 60) hr \(minutes % 60) min" : "\(max(minutes, 1)) min")
    }
}

/// The song playing, on its cover's color, with play and pause.
struct NowCard: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var player: Player
    let song: Song

    var body: some View {
        HStack(spacing: 14) {
            Cover(url: song.cover, songID: song.id, size: 60, corner: 6)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 7) {
                    PlayingBars(playing: model.playing, size: 11).foregroundStyle(.white)
                    Text(model.playing ? "Now playing" : "Paused").font(.caption.weight(.semibold)).foregroundStyle(.white.opacity(0.75))
                }
                Text(song.title).font(.headline).lineLimit(1)
                Text(song.artist).font(.footnote).foregroundStyle(.white.opacity(0.75)).lineLimit(1)
            }
            Spacer(minLength: 0)
            PlayButton().font(.system(size: 17, weight: .bold)).foregroundStyle(.black).tint(.black)
                .frame(width: 42, height: 42).background(Circle().fill(.white))
                .buttonStyle(.plain)
        }
        .padding(12)
        .background {
            Tinted(url: song.cover, songID: song.id) { RoundedRectangle(cornerRadius: 12, style: .continuous).fill($0) }
        }
    }
}
