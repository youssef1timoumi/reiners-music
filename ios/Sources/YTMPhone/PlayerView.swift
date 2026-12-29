import LinkCore
import SwiftUI

/// Above the tabs while something plays: the song, where it plays when that's the computer,
/// play and next, and how far it's got.
struct MiniPlayer: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var store: SongStore
    @EnvironmentObject var jam: JamModel
    let open: () -> Void
    @State private var devices = false

    var body: some View {
        HStack(spacing: 2) {
            Button(action: open) {
                HStack(spacing: 10) {
                    Cover(url: model.current?.cover, songID: model.current?.id, size: 40, corner: 4)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(model.current?.title ?? "").font(.footnote.weight(.semibold)).lineLimit(1)
                        Group {
                            if let moving = model.moving {
                                Text(moving == .phone ? "Moving to this iPhone…" : "Moving to \(model.computerName)…").foregroundStyle(.gold)
                            } else if model.output == .computer {
                                Text("\(model.current?.artist ?? "") · \(model.computerName)").foregroundStyle(.gold)
                            } else if jam.active {
                                Text("Jam · \(jam.count) listening").foregroundStyle(.gold)
                            } else {
                                Text(model.current?.artist ?? "").foregroundStyle(.white.opacity(0.7))
                            }
                        }
                        .font(.caption).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("Opens the player")
            Button { devices = true } label: { Image(systemName: model.output == .computer ? "desktopcomputer" : "hifispeaker.and.homepod").frame(width: 40, height: 44) }
                .font(.callout)
                .foregroundStyle(model.output == .computer ? Color.gold : .white)
                .accessibilityLabel("Play on")
            PlayButton().font(.title3).frame(width: 40, height: 44)
            Button { model.next() } label: { Image(systemName: "forward.end.fill").frame(width: 36, height: 44) }
                .font(.callout)
                .accessibilityLabel("Next")
        }
        .tint(.white)
        .padding(.leading, 8).padding(.trailing, 6)
        .frame(height: 56)
        .overlay(alignment: .bottom) { Progress().frame(height: 2).padding(.horizontal, 8) }
        .background {
            Tinted(url: model.current?.cover, songID: model.current?.id) { color in
                RoundedRectangle(cornerRadius: 8, style: .continuous).fill(color)
            }
        }
        .padding(.horizontal, 8)
        .padding(.top, 14)
        .padding(.bottom, 4)
        // Rows fade out behind it, rather than show through under it.
        .background { LinearGradient(colors: [.page.opacity(0), .page.opacity(0.95)], startPoint: .top, endPoint: .bottom).allowsHitTesting(false) }
        .sheet(isPresented: $devices) { DevicesView().presentationDetents([.medium, .large]) }
    }

    /// How far the song has got, as a thin line.
    private struct Progress: View {
        @EnvironmentObject var model: AppModel

        var body: some View {
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                GeometryReader { box in
                    let part = model.duration > 0 ? min(model.position / model.duration, 1) : 0
                    ZStack(alignment: .leading) {
                        Capsule().fill(.white.opacity(0.25))
                        Capsule().fill(.white).frame(width: box.size.width * part)
                    }
                }
            }
            .accessibilityHidden(true)
        }
    }
}

struct PlayButton: View {
    @EnvironmentObject var model: AppModel
    // Plays and pauses on the phone are told by the player.
    @EnvironmentObject var player: Player

    var body: some View {
        Button { model.toggle() } label: {
            if model.loading {
                ProgressView()
            } else {
                Image(systemName: model.playing ? "pause.fill" : "play.fill")
                    .contentTransition(.symbolEffect(.replace))
            }
        }
        .disabled(model.loading)
        .accessibilityLabel(model.playing ? "Pause" : "Play")
    }
}

struct PlayerView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var store: SongStore
    @EnvironmentObject var player: Player
    @EnvironmentObject var jam: JamModel
    @State private var showJam = false
    @State private var showQueue = false
    @State private var showEffects = false
    @State private var showDevices = false
    @State private var toDiscord = false
    @AppStorage("showLyrics") private var showLyrics = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 20) {
            top
            if showLyrics, let song = model.current, !song.id.isEmpty {
                LyricsView(song: song)
                    .frame(maxHeight: .infinity)
                    .transition(.opacity)
            } else {
                Spacer(minLength: 0)
                Cover(url: model.current?.cover, songID: model.current?.id, corner: 8, big: true)
                    .aspectRatio(1, contentMode: .fit)
                    .shadow(color: .black.opacity(0.5), radius: 24, y: 12)
                    .scaleEffect(model.playing || model.output == .computer ? 1 : 0.9)
                    .animation(.spring(duration: 0.4), value: model.playing)
                    .transition(.opacity)
                Spacer(minLength: 0)
            }
            title
            if let song = model.current, model.output == .phone {
                if jam.active, let name = jam.by[song.id] {
                    Label("Added by \(name)", systemImage: "person.crop.circle").font(.footnote.weight(.medium)).foregroundStyle(.white.opacity(0.75))
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                OnceNote(song: song)
            }
            SeekBar()
            HStack {
                IconToggle(icon: "shuffle", name: "Shuffle", on: $model.shuffle)
                    .opacity(model.output == .phone && !jam.active ? 1 : 0)
                    .disabled(jam.active)
                Spacer()
                Button { model.previous() } label: { Image(systemName: "backward.end.fill") }
                    .font(.title)
                    .accessibilityLabel("Previous")
                Spacer()
                PlayButton()
                    .font(.system(size: 34))
                    .foregroundStyle(.black)
                    .frame(width: 72, height: 72)
                    .background(Circle().fill(.white))
                Spacer()
                Button { model.next() } label: { Image(systemName: "forward.end.fill") }
                    .font(.title)
                    .accessibilityLabel("Next")
                Spacer()
                IconToggle(icon: "repeat.1", name: "Repeat this song", on: $model.repeatOne)
                    .opacity(model.output == .phone && !jam.guest ? 1 : 0)
                    .disabled(jam.guest)
            }
            .font(.title3)
            FarVolumeBar(far: model.far)
            tools
        }
        .tint(.primary)
        .padding(.horizontal, 24)
        .padding(.bottom, 16)
        .background {
            Tinted(url: model.current?.cover, songID: model.current?.id) { color in
                LinearGradient(colors: [color, color.opacity(0.45), .page], startPoint: .top, endPoint: .bottom)
            }
            .background(Color.page)
            .ignoresSafeArea()
        }
        .asksHowToGet(model, shown: !showQueue)
        .sheet(isPresented: $toDiscord) {
            DiscordSheet(discord: model.discord, songs: model.current.map { [$0] } ?? [], title: model.current?.title ?? "")
        }
        .sheet(isPresented: $showQueue) { QueueView().addsToPlaylists(model, shown: showQueue).asksHowToGet(model, shown: showQueue) }
        .addsToPlaylists(model, shown: !showQueue)
        .sheet(isPresented: $showJam) { JamView() }
        .sheet(isPresented: $showEffects) { EffectsView() }
        .sheet(isPresented: $showDevices) { DevicesView().presentationDetents([.medium, .large]) }
        .toasts()
        .problems()
    }

    private var top: some View {
        HStack {
            Button { dismiss() } label: { Image(systemName: "chevron.down").frame(width: 44, height: 44, alignment: .leading) }
                .accessibilityLabel("Close")
            Spacer()
            VStack(spacing: 2) {
                Text(jam.active ? "Jam" : "Playing on").font(.caption2).foregroundStyle(.white.opacity(0.7))
                Text(jam.active ? "\(jam.count) listening" : model.output == .phone ? "This iPhone" : model.computerName).font(.caption.weight(.semibold)).lineLimit(1)
            }
            .accessibilityElement(children: .combine)
            Spacer()
            Menu {
                if let song = model.current, !song.id.isEmpty {
                    if model.link != nil { Button("Add to playlist…", systemImage: "plus.circle") { model.adding = Adding(songs: [song]) } }
                    if !store.isDownloaded(song) { Button("Download", systemImage: "arrow.down.circle") { model.download([song]) } }
                    Button("Play on Discord", systemImage: "headphones") { toDiscord = true }
                }
            } label: {
                Image(systemName: "ellipsis").frame(width: 44, height: 44, alignment: .trailing).contentShape(Rectangle())
            }
            .accessibilityLabel("More")
        }
        .font(.title3.weight(.semibold))
        .padding(.top, 8)
    }

    private var title: some View {
        HStack(alignment: .center, spacing: 18) {
            VStack(alignment: .leading, spacing: 4) {
                Text(model.current?.title ?? "Nothing playing").font(.title2.bold()).lineLimit(2)
                Text(model.current?.artist ?? "").font(.body).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            if let song = model.current, !song.id.isEmpty {
                if model.link != nil {
                    Button { model.adding = Adding(songs: [song]) } label: { Image(systemName: "plus.circle") }
                        .font(.title2)
                        .accessibilityLabel("Add to playlist")
                }
                DownloadButton(song: song).font(.title2)
            }
        }
    }

    private var tools: some View {
        HStack(spacing: 0) {
            Button { showDevices = true } label: {
                Image(systemName: model.output == .phone ? "hifispeaker.and.homepod" : "desktopcomputer").frame(width: 44, height: 36, alignment: .leading)
            }
            .tint(model.output == .computer ? .gold : .primary)
            .accessibilityLabel("Play on")
            Spacer()
            Button { showJam = true } label: { Image(systemName: jam.active ? "person.2.wave.2.fill" : "person.2.wave.2") }
                .tint(jam.active ? .gold : .primary)
                .accessibilityLabel(jam.active ? "Jam, \(jam.count) listening" : "Listen together")
                .frame(width: 44)
            if model.output == .phone {
                Button { showEffects = true } label: { Image(systemName: "slider.horizontal.3") }
                    .tint(!player.heard.isOriginal ? .gold : .primary)
                    .accessibilityLabel("Sound")
                    .frame(width: 44)
            }
            Button { withAnimation(.easeInOut(duration: 0.25)) { showLyrics.toggle() } } label: {
                Image(systemName: showLyrics ? "quote.bubble.fill" : "quote.bubble")
            }
            .tint(showLyrics ? .gold : .primary)
            .accessibilityLabel(showLyrics ? "Hide lyrics" : "Lyrics")
            .frame(width: 44)
            Button { showQueue = true } label: { Image(systemName: "list.bullet") }
                .accessibilityLabel("Queue")
                .frame(width: 44)
        }
        .font(.title3)
    }
}

/// Download, the progress of one, or that it's done; done, a tap offers to delete it.
struct DownloadButton: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var store: SongStore
    let song: Song
    @State private var asking = false

    var body: some View {
        Group {
            if store.isWaiting(song) {
                ProgressView().accessibilityLabel("Downloading")
            } else if store.isDownloaded(song) {
                Button { asking = true } label: { DownloadBadge(size: 22) }
                    .accessibilityLabel("Downloaded")
            } else {
                Button { model.download([song]) } label: { Image(systemName: "arrow.down.circle") }
                    .accessibilityLabel("Download")
            }
        }
        .confirmationDialog("Remove the download?", isPresented: $asking, titleVisibility: .visible) {
            Button("Remove download", role: .destructive) { store.delete(song) }
        } message: {
            Text("\(song.title) leaves this iPhone.")
        }
    }
}

struct IconToggle: View {
    let icon: String
    let name: String
    @Binding var on: Bool

    var body: some View {
        Button { on.toggle() } label: { Image(systemName: icon) }
            .tint(on ? .gold : .primary)
            .accessibilityLabel(name)
            .accessibilityValue(on ? "On" : "Off")
    }
}

struct SeekBar: View {
    @EnvironmentObject var model: AppModel
    @State private var drag: Double?

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { _ in
            let length = max(model.duration, 1)
            let at = min(max(drag ?? model.position, 0), length)
            VStack(spacing: 2) {
                GeometryReader { box in
                    let x = box.size.width * at / length
                    ZStack(alignment: .leading) {
                        Capsule().fill(.white.opacity(0.25)).frame(height: 4)
                        Capsule().fill(.white).frame(width: x, height: 4)
                        Circle().fill(.white).frame(width: drag == nil ? 12 : 18, height: drag == nil ? 12 : 18)
                            .position(x: x, y: box.size.height / 2)
                    }
                    .frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0)
                        .onChanged { drag = min(max($0.location.x / max(box.size.width, 1), 0), 1) * length }
                        .onEnded { _ in
                            if let to = drag { model.seek(to) }
                            drag = nil
                        })
                }
                .frame(height: 28)
                .animation(.easeOut(duration: 0.15), value: drag == nil)
                HStack {
                    Text(clock(at))
                    Spacer()
                    Text("-" + clock(max(model.duration - at, 0)))
                }
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.white.opacity(0.7))
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Position")
            .accessibilityValue("\(clock(at)) of \(clock(model.duration))")
            .accessibilityAdjustableAction { model.seek(min(max(at + ($0 == .increment ? 10 : -10), 0), length)) }
        }
    }

    private func clock(_ seconds: Double) -> String {
        let s = Int(max(seconds, 0))
        return String(format: "%d:%02d", s / 60, s % 60)
    }
}
