import LinkCore
import SwiftUI

// A song that isn't on this iPhone, with no computer or server to play it from: it has to be
// downloaded first, to keep or for one time.

extension View {
    func asksHowToGet(_ model: AppModel, shown: Bool) -> some View {
        sheet(item: Binding(get: { shown ? model.asking : nil }, set: { if shown { model.asking = $0 } })) { AskToPlay(asked: $0) }
    }
}

struct AskToPlay: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let asked: AppModel.PlayAsk

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(spacing: 14) {
                Cover(url: asked.whole ? asked.card?.cover ?? asked.song.cover : asked.song.cover, songID: asked.song.id, size: 60, corner: 4)
                VStack(alignment: .leading, spacing: 3) {
                    Text(asked.whole ? asked.card?.title ?? asked.song.title : asked.song.title).font(.headline).lineLimit(1)
                    Text(asked.whole ? "\(asked.songs.count) songs" : asked.song.artist).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("Download it to play it").font(.title3.bold())
                Text("\(asked.whole ? "These songs aren't" : "This song isn't") on your iPhone. \(model.whyNotDirect)")
                    .font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            VStack(spacing: 10) {
                if asked.whole {
                    choice("arrow.down.circle.fill", "Save all \(asked.songs.count) songs", "They stay on this iPhone, with their lyrics, until you delete them.", main: true) {
                        model.getAll(asked)
                    }
                } else {
                    choice("arrow.down.circle.fill", "Save on this iPhone", "Stays with its lyrics until you delete it. Plays without a connection.", main: true) {
                        model.get(asked, keep: true)
                    }
                }
                choice("1.circle", asked.whole ? "Play only the first, once" : "Play it once", "Removed by itself when it ends, or when you play something else.") {
                    model.get(asked, keep: false)
                }
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 30)
        .padding(.bottom, 12)
        .frame(maxHeight: .infinity, alignment: .top)
        .presentationDetents([.height(430)])
        .presentationDragIndicator(.visible)
        .presentationBackground(Color(white: 0.1))
    }

    private func choice(_ icon: String, _ title: String, _ text: String, main: Bool = false, _ act: @escaping () -> Void) -> some View {
        Button {
            dismiss()
            act()
        } label: {
            HStack(spacing: 14) {
                Image(systemName: icon).font(.title2)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.body.weight(.semibold))
                    Text(text).font(.footnote).opacity(0.75).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .foregroundStyle(main ? .black : .white)
            .padding(14)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(main ? Color.gold : Color(white: 0.18)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// In the player, for a song that's here for one time.
struct OnceNote: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var store: SongStore
    let song: Song

    var body: some View {
        if store.isOnce(song.id) {
            HStack(spacing: 10) {
                Image(systemName: "1.circle")
                Text("Plays once, then it's removed")
                Spacer(minLength: 0)
                Button("Keep it") { model.download([song]) }.fontWeight(.bold).foregroundStyle(Color.gold).buttonStyle(.plain)
            }
            .font(.footnote.weight(.medium))
            .padding(.horizontal, 14).frame(height: 40)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.black.opacity(0.28)))
        }
    }
}
