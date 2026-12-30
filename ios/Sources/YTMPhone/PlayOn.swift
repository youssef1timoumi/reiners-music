import LinkCore
import SwiftUI

// Play on: every place the music can go, in one list, as the system's AirPlay picker shows
// speakers. This iPhone, the computer and its speakers, Discord's voice channels once a key
// is added, and your other signed-in devices.

/// One place to play: an icon in a rounded square, its name, and a check when it's the one.
struct RouteRow: View {
    let icon: String
    let name: String
    var detail: String?
    var on = false
    var busy = false
    var tint: Color = .gold
    var indent = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.system(size: indent ? 14 : 16, weight: .semibold))
                    .frame(width: indent ? 28 : 34, height: indent ? 28 : 34)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(on ? tint : Color.white.opacity(0.1)))
                    .foregroundStyle(on ? (tint == .gold ? Color.black : .white) : .primary)
                VStack(alignment: .leading, spacing: 1) {
                    Text(name).font(.body.weight(on ? .semibold : .regular)).lineLimit(1)
                    if let detail {
                        Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
                if busy {
                    ProgressView()
                } else if on {
                    Image(systemName: "checkmark").font(.body.weight(.semibold)).foregroundStyle(tint)
                }
            }
            .padding(.leading, indent ? 22 : 0)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// The sections of Play on, for a list.
struct PlayOnSections: View {
    @EnvironmentObject var model: AppModel
    /// Your other signed-in devices too (the Devices tab lists them already).
    var devices = true

    private var speakers: [Outputs.Output] { model.connected ? model.outputs?.outputs ?? [] : [] }

    var body: some View {
        Section {
            RouteRow(icon: "iphone", name: "This iPhone",
                     on: model.output == .phone && model.moving == nil, busy: model.moving == .phone) { model.move(to: .phone) }
            if model.link != nil {
                RouteRow(icon: "desktopcomputer", name: model.computers.current?.shownName ?? model.computerName, detail: computerDetail,
                         on: model.output == .computer && model.moving == nil, busy: model.moving == .computer && model.movingTo == nil) { model.move(to: .computer) }
                    .disabled(!model.connected)
                ForEach(speakers) { out in
                    RouteRow(icon: icon(out.kind), name: out.name,
                             on: model.output == .computer && model.outputs?.current == out.id, indent: true) { model.playOnComputer(out) }
                }
            }
            ForEach(model.computers.all.filter { $0.id != model.computers.current?.id }) { c in
                RouteRow(icon: "desktopcomputer", name: c.shownName, detail: otherDetail(c), busy: model.movingTo?.id == c.id) { model.move(to: c) }
                    .disabled(!isOpen(c) || model.moving != nil)
            }
        }
        .listRowBackground(Color.white.opacity(0.07))
        .task(id: model.connected) {
            while !Task.isCancelled, model.connected {
                await model.loadOutputs()
                try? await Task.sleep(for: .seconds(4))
            }
        }
        .looksAtComputers(model)
        DiscordSection(discord: model.discord)
        if devices, !model.otherDevices.isEmpty {
            Section {
                ForEach(model.otherDevices) { device in
                    RouteRow(icon: device.kind == "iphone" ? "iphone" : "desktopcomputer", name: device.name,
                             detail: device.online ? device.now?.title : "Offline") { model.playOn(device) }
                        .disabled(!device.online)
                }
            } header: {
                Text("Your devices").font(.headline).foregroundStyle(.primary).textCase(nil)
            }
            .listRowBackground(Color.white.opacity(0.07))
        }
    }

    private var computerDetail: String? {
        guard model.connected else { return "Not reachable" }
        guard let pc = model.pc, !pc.title.isEmpty else { return nil }
        return (pc.playing ? "Playing " : "Paused: ") + pc.title
    }

    private func isOpen(_ c: LinkedComputer) -> Bool {
        if case .open = model.others[c.id] { true } else { false }
    }

    private func otherDetail(_ c: LinkedComputer) -> String? {
        switch model.others[c.id] {
        case .open(let song): song.map { "Playing " + $0 }
        case .away: "Not reachable"
        case .unlinked: "Has a new code. Scan it again"
        case nil: "Looking for it…"
        }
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

/// The player's Play on sheet.
struct DevicesView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            SheetBar(title: "Play on")
            List { PlayOnSections() }
                .asksDiscordKey(model.discord)
                .listStyle(.insetGrouped)
                .contentMargins(.top, 4, for: .scrollContent)
                .scrollContentBackground(.hidden)
        }
        .presentationBackground(Color.sheet)
        .presentationDragIndicator(.visible)
        .toasts()
        .problems()
        // Closes once the music has got where it was sent.
        .onChange(of: model.moving) { was, now in
            if was != nil, now == nil, model.error == nil { dismiss() }
        }
    }
}

struct DiscordBadge: View {
    var size: CGFloat = 34

    var body: some View {
        Image(systemName: "headphones")
            .font(.system(size: size * 0.46, weight: .semibold))
            .frame(width: size, height: size)
            .background(RoundedRectangle(cornerRadius: size * 0.24, style: .continuous).fill(Color.discord))
            .foregroundStyle(.white)
            .accessibilityHidden(true)
    }
}

/// Discord in Play on: a way to add a key, then the voice channels it can play in. A
/// channel plays `songs` (the queue from what plays now, unless given).
struct DiscordSection: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject var discord: DiscordModel
    var songs: [Song]?
    var title: String?

    private var toSend: [Song] {
        if let songs { return songs }
        guard let index = model.index, model.queue.indices.contains(index) else { return model.current.map { [$0] } ?? [] }
        return Array(model.queue[index...])
    }

    private var name: String {
        title ?? model.current.map { "\($0.title) and what's next" } ?? "From \(UIDevice.current.name)"
    }

    var body: some View {
        Section {
            if discord.key == nil {
                Button { discord.askingKey = true } label: {
                    HStack(spacing: 12) {
                        DiscordBadge()
                        VStack(alignment: .leading, spacing: 1) {
                            Text("Add a voice channel").font(.body)
                            Text("With a key from /music").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                        Image(systemName: "plus").font(.body.weight(.semibold)).foregroundStyle(Color.discord)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            } else {
                ForEach(discord.playing) { DiscordNow(discord: discord, list: $0) }
                ForEach(discord.guilds ?? []) { guild in
                    if let all = discord.channels[guild.id] {
                        ForEach(all) { channel in
                            let here = discord.playing.contains { $0.channel == channel.id }
                            RouteRow(icon: here ? "speaker.wave.2.fill" : "speaker.wave.2", name: plainChannel(channel.name),
                                     detail: detail(channel, guild), on: here, busy: discord.starting == channel.id, tint: .discord) {
                                Task { await send(to: channel, of: guild) }
                            }
                            .disabled(toSend.isEmpty || discord.starting != nil)
                        }
                    } else {
                        HStack { Spacer(); ProgressView(); Spacer() }
                            .task { if discord.channels[guild.id] == nil { await discord.loadChannels(guild) } }
                    }
                }
                if discord.guilds?.isEmpty == true {
                    Text("No voice channel for this key. Type /music in Discord for a new one.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
        } header: {
            HStack {
                Text("Discord").font(.headline).foregroundStyle(.primary).textCase(nil)
                Spacer()
                if discord.key != nil {
                    Menu {
                        Button("Use another key", systemImage: "key") { discord.forget(); discord.askingKey = true }
                        Button("Remove key", systemImage: "xmark", role: .destructive) { discord.forget() }
                    } label: {
                        Image(systemName: "ellipsis").font(.footnote.weight(.bold)).frame(width: 30, height: 20)
                    }
                    .accessibilityLabel("Discord key")
                }
            }
        } footer: {
            if let problem = discord.problem {
                Label(problem, systemImage: "exclamationmark.circle").foregroundStyle(.red)
            } else if discord.key != nil, toSend.isEmpty {
                Text("Play something first, or open a playlist and pick Play on Discord.")
            }
        }
        .listRowBackground(Color.white.opacity(0.07))
    }

    private func detail(_ channel: DiscordChannel, _ guild: DiscordGuild) -> String {
        let people = channel.members == 0 ? nil : channel.members == 1 ? "1 person" : "\(channel.members) people"
        return [guild.name, people].compactMap { $0 }.joined(separator: " · ")
    }

    /// The music goes to Discord: what plays here stops, as when it moves to a speaker.
    private func send(to channel: DiscordChannel, of guild: DiscordGuild) async {
        let songs = toSend
        if await discord.play(songs, title: name, in: channel, of: guild, through: model),
           self.songs == nil, model.output == .phone, model.playing {
            model.toggle()
        }
    }
}

/// Asks for the key /music gives.
struct DiscordKeySheet: View {
    @ObservedObject var discord: DiscordModel
    @Environment(\.dismiss) private var dismiss
    @State private var typed = ""
    @FocusState private var focused: Bool

    private var ready: Bool { DiscordModel.isKey(typed.trimmingCharacters(in: .whitespacesAndNewlines)) }

    var body: some View {
        NavigationStack {
            VStack(spacing: 24) {
                VStack(spacing: 14) {
                    DiscordBadge(size: 64)
                    Text("Add Discord").font(.title2.bold())
                    Text("In a voice channel, type **/music**. Copy the key it gives you and paste it here.")
                        .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                }
                .padding(.top, 8)
                HStack(spacing: 10) {
                    TextField("Key", text: $typed)
                        .font(.system(.callout, design: .monospaced))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .focused($focused)
                        .submitLabel(.done)
                        .onSubmit(add)
                    Button(typed.isEmpty ? "Paste" : "Clear") {
                        typed = typed.isEmpty ? UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "" : ""
                    }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.discord)
                }
                .padding(.horizontal, 16).frame(height: 52)
                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.white.opacity(0.08)))
                if let problem = discord.problem {
                    Text(problem).font(.footnote).foregroundStyle(.red).multilineTextAlignment(.center)
                }
                Button(action: add) {
                    Group {
                        if discord.checking { ProgressView().tint(.white) } else { Text("Add").font(.body.weight(.semibold)) }
                    }
                    .frame(maxWidth: .infinity).frame(height: 52)
                }
                .buttonStyle(Solid(fill: .discord, ink: .white))
                .disabled(!ready || discord.checking)
                Spacer(minLength: 0)
                Text("A key lasts 12 hours, for the channel you got it in. It's never saved on this iPhone.")
                    .font(.caption).foregroundStyle(.tertiary).multilineTextAlignment(.center)
            }
            .padding(24)
            .toolbar { Button("Cancel") { dismiss() } }
        }
        .presentationDetents([.medium, .large])
        .onAppear { discord.problem = nil }
        // Pasted key, straight in.
        .onChange(of: typed) { if ready, !discord.checking { add() } }
    }

    private func add() {
        guard ready else { return }
        Task {
            await discord.use(typed)
            if discord.key != nil { dismiss() }
        }
    }
}

/// A playlist the bot plays: what, where, and its buttons.
struct DiscordNow: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject var discord: DiscordModel
    let list: DiscordPlaying

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                DiscordBadge()
                VStack(alignment: .leading, spacing: 1) {
                    Text(list.song ?? "Starting…").font(.body.weight(.semibold)).lineLimit(1)
                    Text(list.paused ? "Paused in \(plainChannel(list.name))" : "Playing in \(plainChannel(list.name))")
                        .font(.caption).foregroundStyle(Color.discord).lineLimit(1)
                }
                Spacer(minLength: 0)
                control(list.paused ? "play.fill" : "pause.fill", list.paused ? "Resume" : "Pause") {
                    await discord.command(list, list.paused ? "resume" : "pause")
                }
                control("forward.fill", "Next") { await discord.command(list, "skip") }
                control("stop.fill", "Stop") { await discord.command(list, "stop") }
            }
            if !list.sent, list.count > 0 {
                ProgressView(value: Double(list.have), total: Double(list.count)).tint(.discord)
                    .accessibilityLabel("Songs sent: \(list.have) of \(list.count)")
            }
            VolumeBar(far: model.far, place: .discord(list.id), tint: .discord)
        }
        .padding(.vertical, 4)
    }

    private func control(_ icon: String, _ name: String, _ act: @escaping () async -> Void) -> some View {
        Button { Task { await act() } } label: {
            Image(systemName: icon).font(.body.weight(.semibold)).frame(width: 34, height: 34)
        }
        .buttonStyle(.borderless)
        .tint(.primary)
        .accessibilityLabel(name)
    }
}

/// A playlist or album to Discord: the key first if there's none, then its channels.
struct DiscordSheet: View {
    @ObservedObject var discord: DiscordModel
    let songs: [Song]
    let title: String

    var body: some View {
        VStack(spacing: 0) {
            SheetBar(title: "Play on Discord")
            List {
                Section {
                    HStack(spacing: 12) {
                        Cover(url: songs.first?.cover, corner: 6).frame(width: 48, height: 48)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(title).font(.body.weight(.semibold)).lineLimit(1)
                            Text(songs.count == 1 ? "1 song" : "\(min(songs.count, 1000)) songs").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                .listRowBackground(Color.white.opacity(0.07))
                DiscordSection(discord: discord, songs: songs, title: title)
            }
            .asksDiscordKey(discord)
            .listStyle(.insetGrouped)
            .contentMargins(.top, 4, for: .scrollContent)
            .scrollContentBackground(.hidden)
        }
        .presentationBackground(Color.sheet)
        .presentationDragIndicator(.visible)
        .toasts()
        .problems()
    }
}

extension View {
    /// Keeps up with the computers that are linked but not in use, while they're listed.
    func looksAtComputers(_ model: AppModel) -> some View {
        task(id: model.computers.current?.id) {
            while !Task.isCancelled, model.computers.all.count > 1 {
                await model.lookAtOthers()
                try? await Task.sleep(for: .seconds(4))
            }
        }
    }

    /// The screen that holds a `DiscordSection`: it shows the key sheet (a sheet inside a
    /// list's rows may never come up) and keeps what the bot plays up to date.
    func asksDiscordKey(_ discord: DiscordModel) -> some View {
        modifier(AsksDiscordKey(discord: discord))
    }
}

private struct AsksDiscordKey: ViewModifier {
    @ObservedObject var discord: DiscordModel

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: $discord.askingKey) { DiscordKeySheet(discord: discord) }
            .task(id: discord.key) {
                while !Task.isCancelled, discord.key != nil {
                    await discord.refresh()
                    try? await Task.sleep(for: .seconds(3))
                }
            }
    }
}
