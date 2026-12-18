import LinkCore
import SwiftUI

/// Above the tabs while something plays: the song, play and next, how far it's got, and
/// where it plays when that's the computer.
struct MiniPlayer: View {
    @EnvironmentObject var model: AppModel
    let open: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Button(action: open) {
                    HStack(spacing: 12) {
                        Cover(url: model.current?.cover, songID: model.current?.id, size: 44)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(model.current?.title ?? "").font(.subheadline.weight(.semibold)).lineLimit(1)
                            Text(model.current?.artist ?? "").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                PlayButton().font(.title2).frame(width: 40, height: 40)
                Button { model.next() } label: { Image(systemName: "forward.fill") }
                    .font(.title3)
                    .frame(width: 36, height: 40)
                    .accessibilityLabel("Next")
            }
            .tint(.primary)
            .padding(.horizontal, 10)
            .padding(.top, 8)
            .padding(.bottom, strip ? 6 : 8)
            if let moving = model.moving {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.mini).tint(.red)
                    Text(moving == .phone ? "Moving to this iPhone…" : "Moving to \(model.computerName)…")
                }
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.red)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 14)
                .padding(.bottom, 8)
            } else if model.output == .computer {
                Label("Playing on \(model.computerName)", systemImage: "desktopcomputer")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.red)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 14)
                    .padding(.bottom, 8)
            }
            Progress().frame(height: 2).padding(.horizontal, 10)
        }
        // Tinted by the song's cover, as on the big music apps.
        .background {
            ZStack {
                Rectangle().fill(.ultraThinMaterial)
                Tint(url: model.current?.cover, songID: model.current?.id)
            }
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.white.opacity(0.08)))
        .shadow(color: .black.opacity(0.35), radius: 12, y: 4)
        .padding(.horizontal, 8)
        .padding(.bottom, 6)
    }

    /// The cover, stretched and blurred to a wash of its colors.
    private struct Tint: View {
        @EnvironmentObject var store: SongStore
        var url: String?
        var songID: String?

        var body: some View {
            // The cover fills the player's own frame and no more: scaled to fill
            // on its own, it would grow to the cover's size and spill out.
            Color.clear
                .overlay {
                    AsyncImage(url: songID.flatMap { store.cover($0) } ?? url.flatMap { URL(string: $0) }) { image in
                        image.resizable().scaledToFill().blur(radius: 30).saturation(1.4).opacity(0.55)
                    } placeholder: {
                        Color.clear
                    }
                }
                .clipped()
                .overlay(Color.black.opacity(0.25))
            .allowsHitTesting(false)
            .animation(.easeInOut(duration: 0.5), value: songID)
        }
    }

    private var strip: Bool { model.output == .computer || model.moving != nil }

    /// How far the song has got, as a thin line.
    private struct Progress: View {
        @EnvironmentObject var model: AppModel

        var body: some View {
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                GeometryReader { box in
                    let part = model.duration > 0 ? min(model.position / model.duration, 1) : 0
                    ZStack(alignment: .leading) {
                        Capsule().fill(.white.opacity(0.12))
                        Capsule().fill(.white.opacity(0.85)).frame(width: box.size.width * part)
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
    @State private var showQueue = false
    @State private var showEffects = false
    @State private var showDevices = false
    @AppStorage("showLyrics") private var showLyrics = false

    var body: some View {
        VStack(spacing: 20) {
            Capsule().fill(.white.opacity(0.35)).frame(width: 38, height: 5).padding(.top, 10)
            if showLyrics, let song = model.current, !song.id.isEmpty {
                LyricsView(song: song)
                    .frame(maxHeight: .infinity)
                    .transition(.opacity)
            } else {
                Spacer(minLength: 0)
                Cover(url: model.current?.cover, songID: model.current?.id)
                    .aspectRatio(1, contentMode: .fit)
                    .shadow(color: .black.opacity(0.5), radius: 24, y: 12)
                    .scaleEffect(model.playing || model.output == .computer ? 1 : 0.9)
                    .animation(.spring(duration: 0.4), value: model.playing)
                    .transition(.opacity)
                Spacer(minLength: 0)
            }
            title
            SeekBar()
            HStack {
                IconToggle(icon: "shuffle", name: "Shuffle", on: $model.shuffle)
                    .opacity(model.output == .phone ? 1 : 0)
                Spacer()
                Button { model.previous() } label: { Image(systemName: "backward.fill") }
                    .font(.title)
                    .accessibilityLabel("Previous")
                Spacer()
                PlayButton()
                    .font(.system(size: 34))
                    .foregroundStyle(.black)
                    .frame(width: 72, height: 72)
                    .background(Circle().fill(.white))
                Spacer()
                Button { model.next() } label: { Image(systemName: "forward.fill") }
                    .font(.title)
                    .accessibilityLabel("Next")
                Spacer()
                IconToggle(icon: "repeat.1", name: "Repeat this song", on: $model.repeatOne)
                    .opacity(model.output == .phone ? 1 : 0)
            }
            .font(.title3)
            tools
        }
        .tint(.primary)
        .padding(.horizontal, 24)
        .padding(.bottom, 16)
        .background { Backdrop(url: model.current?.cover, songID: model.current?.id) }
        .sheet(isPresented: $showQueue) { QueueView().addsToPlaylists(model, shown: showQueue) }
        .addsToPlaylists(model, shown: !showQueue)
        .sheet(isPresented: $showEffects) { EffectsView().presentationDetents([.medium]) }
        .sheet(isPresented: $showDevices) { DevicesView().presentationDetents([.medium, .large]) }
    }

    private var title: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 4) {
                Text(model.current?.title ?? "Nothing playing").font(.title2.bold()).lineLimit(2)
                Text(model.current?.artist ?? "").font(.body).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            if let song = model.current, !song.id.isEmpty {
                Button { model.adding = Adding(songs: [song]) } label: { Image(systemName: "plus.circle") }
                    .font(.title2)
                    .accessibilityLabel("Add to playlist")
                DownloadButton(song: song).font(.title2)
            }
        }
    }

    private var tools: some View {
        HStack(spacing: 0) {
            Button { showDevices = true } label: {
                Label(model.moving != nil ? "Moving…" : model.output == .phone ? "This iPhone" : model.computerName,
                      systemImage: model.output == .phone ? "iphone" : "desktopcomputer")
                    .font(.footnote.weight(.semibold))
                    .lineLimit(1)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(Capsule().fill(model.output == .computer ? Color.red.opacity(0.25) : Color.white.opacity(0.1)))
                    .foregroundStyle(model.output == .computer ? Color.red : Color.primary)
            }
            .accessibilityLabel("Play on")
            Spacer()
            if model.output == .phone {
                Button { showEffects = true } label: { Image(systemName: "slider.horizontal.3") }
                    .tint(player.speed != 1 || player.reverbAmount > 0 ? .red : .primary)
                    .accessibilityLabel("Slowed and reverb")
                    .frame(width: 44)
            }
            Button { withAnimation(.easeInOut(duration: 0.25)) { showLyrics.toggle() } } label: {
                Image(systemName: showLyrics ? "quote.bubble.fill" : "quote.bubble")
            }
            .tint(showLyrics ? .red : .primary)
            .accessibilityLabel(showLyrics ? "Hide lyrics" : "Lyrics")
            .frame(width: 44)
            Button { showQueue = true } label: { Image(systemName: "list.bullet") }
                .accessibilityLabel("Queue")
                .frame(width: 44)
        }
        .font(.title3)
    }
}

/// The cover, blown up and blurred, behind the player.
struct Backdrop: View {
    @EnvironmentObject var store: SongStore
    var url: String?
    var songID: String?

    var body: some View {
        ZStack {
            Color.black
            AsyncImage(url: songID.flatMap { store.cover($0) } ?? url.flatMap { URL(string: $0) }) { image in
                image.resizable().scaledToFill().blur(radius: 60).opacity(0.7)
            } placeholder: {
                Color.clear
            }
            LinearGradient(colors: [.black.opacity(0.15), .black.opacity(0.75)], startPoint: .top, endPoint: .bottom)
        }
        .ignoresSafeArea()
        .animation(.easeInOut(duration: 0.6), value: songID)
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
                Button { asking = true } label: { Image(systemName: "arrow.down.circle.fill").foregroundStyle(.red) }
                    .accessibilityLabel("Downloaded")
            } else {
                Button { model.download([song]) } label: { Image(systemName: "arrow.down.circle") }
                    .accessibilityLabel("Download")
            }
        }
        .confirmationDialog("Remove the download?", isPresented: $asking, titleVisibility: .visible) {
            Button("Remove download", role: .destructive) { store.delete(song) }
        } message: {
            Text("\(song.title) won't play without your computer anymore.")
        }
    }
}

/// Where the music plays, like a speaker picker: big cards, the one playing lit up, and
/// the one it's moving to with a spinner until it's there.
struct DevicesView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 12) {
                    DeviceCard(output: .phone, name: "This iPhone", icon: "iphone",
                               note: "Plays on this phone, with or without Wi-Fi")
                    if model.link != nil {
                        ComputerCard()
                    } else {
                        NavigationLink { LinkFirst() } label: {
                            Label("Link your computer", systemImage: "qrcode.viewfinder")
                                .frame(maxWidth: .infinity).padding()
                                .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(.white.opacity(0.06)))
                        }
                    }
                    ForEach(model.otherDevices) { AccountDeviceRow(device: $0) }
                    Text("What plays carries on from where it is. In Reiner's Music on your computer, Play on lists this iPhone too while the app is open.")
                        .font(.footnote).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 4)
                }
                .padding(16)
            }
            .navigationTitle("Play on")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() } }
        }
        // Closes once the music has got where it was sent.
        .onChange(of: model.moving) { was, now in
            if was != nil, now == nil, model.error == nil { dismiss() }
        }
    }
}

/// The linked computer by its name, and under it everything it can play on.
struct ComputerCard: View {
    @EnvironmentObject var model: AppModel

    private var rows: [Outputs.Output] { model.connected ? model.outputs?.outputs ?? [] : [] }

    var body: some View {
        VStack(spacing: 6) {
            DeviceCard(output: .computer, name: model.computerName, icon: "desktopcomputer",
                       note: model.connected ? "Reiner's Music on your computer" : "Not reachable: is Reiner's Music open, on the same network?")
                .disabled(!model.connected)
            if !rows.isEmpty {
                VStack(spacing: 0) {
                    ForEach(rows) { out in
                        if out != rows.first { Divider().padding(.leading, 52) }
                        row(out)
                    }
                }
                .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(.white.opacity(0.06)))
                .padding(.leading, 22)
            }
        }
        .task(id: model.connected) {
            while !Task.isCancelled {
                await model.loadOutputs()
                try? await Task.sleep(for: .seconds(4))
            }
        }
    }

    private func row(_ out: Outputs.Output) -> some View {
        let picked = model.outputs?.current == out.id
        let on = picked && model.output == .computer
        return Button { model.playOnComputer(out) } label: {
            HStack(spacing: 14) {
                Image(systemName: icon(out.kind)).frame(width: 24)
                Text(out.name).font(.subheadline.weight(on ? .semibold : .regular)).lineLimit(2).multilineTextAlignment(.leading)
                Spacer(minLength: 0)
                if picked { Image(systemName: "checkmark").font(.subheadline.weight(.bold)) }
            }
            .foregroundStyle(on ? Color.red : .primary)
            .padding(.horizontal, 14).padding(.vertical, 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(picked ? .isSelected : [])
    }

    private func icon(_ kind: String) -> String {
        switch kind {
        case "airplay": "airplayaudio"
        case "chromecast": "tv"
        case "default": "speaker.wave.2"
        default: "hifispeaker"
        }
    }
}

struct DeviceCard: View {
    @EnvironmentObject var model: AppModel
    let output: Output
    let name: String
    let icon: String
    let note: String

    private var on: Bool { model.output == output && model.moving == nil }
    private var going: Bool { model.moving == output }

    var body: some View {
        Button { model.move(to: output) } label: {
            HStack(spacing: 14) {
                Image(systemName: icon)
                    .font(.title2.weight(.semibold))
                    .frame(width: 52, height: 52)
                    .background(Circle().fill(on || going ? Color.red : Color.white.opacity(0.08)))
                    .foregroundStyle(on || going ? .white : .primary)
                VStack(alignment: .leading, spacing: 3) {
                    Text(name).font(.headline).foregroundStyle(on ? .red : .primary).lineLimit(1)
                    Text(status).font(.caption).foregroundStyle(on || going ? .red : .secondary).lineLimit(2)
                }
                Spacer(minLength: 0)
                if going {
                    ProgressView().tint(.red)
                } else if on {
                    Image(systemName: model.playing ? "speaker.wave.2.fill" : "checkmark.circle.fill")
                        .font(.title3)
                        .foregroundStyle(.red)
                        .symbolEffect(.variableColor.iterative, isActive: model.playing)
                }
            }
            .padding(14)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(on || going ? Color.red.opacity(0.14) : Color.white.opacity(0.06))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(on || going ? Color.red.opacity(0.7) : .clear, lineWidth: 1.5)
            )
            .contentShape(RoundedRectangle(cornerRadius: 16))
        }
        .buttonStyle(.plain)
        .animation(.easeInOut(duration: 0.2), value: on)
        .animation(.easeInOut(duration: 0.2), value: going)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private var status: String {
        if going { return output == .phone ? "Getting the song from your computer…" : "Sending to your computer…" }
        if on { return model.playing ? "Playing here" : "Selected" }
        if output == .phone, model.computerPlaying { return "Tap to bring what your computer plays here" }
        return note
    }
}


struct IconToggle: View {
    let icon: String
    let name: String
    @Binding var on: Bool

    var body: some View {
        Button { on.toggle() } label: { Image(systemName: icon) }
            .tint(on ? .red : .primary)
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
            let at = min(drag ?? model.position, length)
            VStack(spacing: 4) {
                Slider(value: Binding(get: { at }, set: { drag = $0 }), in: 0 ... length) { editing in
                    if !editing, let to = drag {
                        model.seek(to)
                        drag = nil
                    }
                }
                .tint(.white)
                .accessibilityLabel("Position")
                HStack {
                    Text(clock(at))
                    Spacer()
                    Text("-" + clock(max(model.duration - at, 0)))
                }
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
            }
        }
    }

    private func clock(_ seconds: Double) -> String {
        let s = Int(max(seconds, 0))
        return String(format: "%d:%02d", s / 60, s % 60)
    }
}

struct QueueView: View {
    @EnvironmentObject var model: AppModel
    @State private var showPlayed = false

    var body: some View {
        NavigationStack {
            Group {
                if model.queueEditable { editable } else { computers }
            }
            .listStyle(.plain)
            .navigationTitle(model.output == .computer ? "Queue on \(model.computerName)" : "Queue")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if model.queueEditable, !upNext.isEmpty {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("Clear", role: .destructive) { model.clearUpNext() }
                    }
                    ToolbarItem(placement: .topBarTrailing) { EditButton() }
                }
            }
        }
    }

    private var played: [Song] {
        guard let i = model.index else { return [] }
        return Array(model.queue[..<i])
    }

    private var upNext: [Song] {
        guard let i = model.index, model.queue.indices.contains(i) else { return model.queueEditable ? [] : model.shownQueue }
        return Array(model.queue[(i + 1)...])
    }

    /// The phone's queue: what plays, then what's next, which moves and goes as you like.
    private var editable: some View {
        List {
            if !played.isEmpty {
                Section {
                    if showPlayed {
                        ForEach(Array(played.enumerated()), id: \.offset) { i, song in
                            SongRow(song: song) { model.jump(i) }.opacity(0.6)
                        }
                    }
                } header: {
                    Button(showPlayed ? "Hide played (\(played.count))" : "Show played (\(played.count))") {
                        withAnimation { showPlayed.toggle() }
                    }
                    .font(.footnote)
                }
            }
            if let i = model.index, let now = model.current {
                Section("Now playing") {
                    SongRow(song: now) { model.jump(i) }
                        .listRowBackground(Color.white.opacity(0.08))
                }
            }
            Section {
                if upNext.isEmpty {
                    Text("Nothing next. Long-press a song, or swipe it right, to add it here.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                ForEach(Array(upNext.enumerated()), id: \.offset) { n, song in
                    SongRow(song: song) { model.jump((model.index ?? 0) + 1 + n) }
                }
                .onMove { model.moveUpNext(from: $0, to: $1) }
                .onDelete { model.removeUpNext(at: $0) }
            } header: {
                HStack {
                    Text(model.shuffle ? "Up next (shuffled)" : "Up next")
                    Spacer()
                    if !upNext.isEmpty { Text("\(upNext.count) songs").foregroundStyle(.secondary) }
                }
            }
        }
    }

    /// The computer's queue, as it is there.
    private var computers: some View {
        ScrollViewReader { scroll in
            List {
                ForEach(Array(model.shownQueue.enumerated()), id: \.offset) { i, song in
                    SongRow(song: song) { model.jump(i) }
                        .listRowBackground(i == model.shownIndex ? Color.white.opacity(0.08) : Color.clear)
                }
            }
            .onAppear {
                if let i = model.shownIndex { scroll.scrollTo(i, anchor: .center) }
            }
        }
    }
}

struct EffectsView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var player: Player

    private var slowed: Binding<Bool> {
        Binding(get: { player.speed < 1 && player.reverbAmount > 0 }, set: { set(speed: $0 ? 0.85 : 1, reverb: $0 ? 30 : 0) })
    }

    var body: some View {
        Form {
            Toggle("Slowed + reverb", isOn: slowed).tint(.red)
            Section {
                VStack(alignment: .leading) {
                    Text("Speed \(Int((player.speed * 100).rounded()))%")
                    Slider(value: $player.speed, in: 0.5 ... 1.5, step: 0.01) { editing in
                        if !editing { model.showOnLockScreen() }
                    }
                    .accessibilityLabel("Speed")
                }
                VStack(alignment: .leading) {
                    Text("Reverb \(Int(player.reverbAmount))%")
                    Slider(value: $player.reverbAmount, in: 0 ... 100, step: 1)
                        .accessibilityLabel("Reverb")
                }
                Button("Back to normal") { set(speed: 1, reverb: 0) }
            } footer: {
                Text("The pitch goes with the speed, like a record. It stays on for every song until you turn it off.")
            }
        }
        .tint(.red)
    }

    private func set(speed: Float, reverb: Float) {
        player.speed = speed
        player.reverbAmount = reverb
        model.showOnLockScreen()
    }
}
