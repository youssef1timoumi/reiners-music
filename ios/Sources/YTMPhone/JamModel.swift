import LinkCore
import SwiftUI

/// Listening together: a room this iPhone hosts, or follows. Everyone gets the songs
/// themself; what's told is which song, and where in it. The desktop app's `ui/jam.rs` and
/// Android's `Jam.kt` do the same: update them together.
@MainActor
final class JamModel: ObservableObject {
    /// The relay the rooms are on (`server/`); every app of ours has the same one.
    static let relay = URL(string: "wss://reinersbot.space/music/together")!
    /// Songs one guest may have waiting at once, as on the computer.
    static let mostWaiting = 5

    @Published private(set) var code: String?
    @Published private(set) var members: [JamMember] = []
    @Published private(set) var host = ""
    @Published private(set) var you = ""
    /// What guests may do.
    @Published private(set) var control = false
    @Published private(set) var adding = true
    @Published private(set) var connecting = false
    @Published private(set) var reconnecting = false
    /// Why the last one didn't start, or ended.
    @Published var problem: String?
    /// A code from a link, waiting for a yes.
    @Published var invited: String?
    /// Song id: who added it.
    @Published private(set) var by: [String: String] = [:]
    private var owner: [String: String] = [:]
    /// Host: each member's sound. Guest: each song's, by its place in the queue.
    private var mixes: [String: SoundMix] = [:]
    @Published private var roomMixes: [SoundMix?] = []
    /// Your sound once its sliders are still, when it last changed, and what the host heard of it.
    private var settled: SoundMix?
    private var changing: (to: SoundMix?, since: Date) = (nil, .distantPast)
    private var told: SoundMix?
    /// Your sound from before, when My mix took its place for the jam.
    private var before: SoundMix?

    private unowned let app: AppModel
    private var connection: JamConnection?
    private var welcomed = false
    /// Host: what the room was last told, and the first song of the queue it knows.
    private var sent: JamState?
    private var sentFrom = 0
    /// Told once a song that was loading plays.
    private var owed = false
    /// Guest: where the host is.
    private var last: JamTick?
    /// Guest: a song that ended here a moment before it did at the host's.
    private var ahead: (was: String, at: Date)?

    init(_ app: AppModel) { self.app = app }

    var active: Bool { connection != nil && welcomed }
    var hosting: Bool { active && you == host }
    var guest: Bool { active && you != host }
    var count: Int { members.count }

    // MARK: In and out

    func start() { connect(Jam.newCode(), create: true) }

    func join(_ text: String) {
        guard let code = Jam.code(in: text) else { return problem = "A jam's code has 6 letters and numbers." }
        if code == self.code { return }
        connect(code, create: false)
    }

    private func connect(_ code: String, create: Bool) {
        leave()
        problem = nil
        self.code = code
        connecting = true
        let connection = JamConnection(relay: Self.relay, code: code, create: create, name: app.shownName)
        self.connection = connection
        Task {
            await connection.start()
            for await event in connection.events {
                guard self.connection === connection else { return }
                take(event)
            }
        }
        Task { [weak self] in
            while let self, self.connection === connection {
                self.tell()
                try? await Task.sleep(for: .milliseconds(300))
            }
        }
    }

    /// The host's room ends with them, as on the computer; a guest only goes.
    func leave() {
        guard let connection else { return }
        let end = hosting
        self.connection = nil
        Task { await connection.leave(end: end) }
        reset()
    }

    private func reset() {
        connection = nil
        code = nil
        members = []
        (you, host) = ("", "")
        (control, adding) = (false, true)
        (welcomed, connecting, reconnecting) = (false, false, false)
        (by, owner) = ([:], [:])
        (sent, last, ahead) = (nil, nil, nil)
        (mixes, roomMixes, told) = ([:], [], nil)
        // Changed meanwhile, it stays as it is.
        if let before, app.player.sound == app.player.myMix { app.player.sound = before }
        before = nil
        app.player.leaveRoom()
    }

    func allow(control: Bool, adding: Bool) {
        (self.control, self.adding) = (control, adding)
        Task { [connection] in await connection?.allow(control: control, adding: adding) }
    }

    private func take(_ event: JamEvent) {
        switch event {
        case .welcome(let you, let host, let control, let adding, let members):
            let again = welcomed
            (self.you, self.host, self.control, self.adding, self.members) = (you, host, control, adding, members)
            (welcomed, connecting, reconnecting) = (true, false, false)
            sent = nil
            told = nil
            if !again {
                // Your songs as they are, and a mix saved: that's your sound here.
                if app.player.sound.isOriginal, let mine = app.player.myMix {
                    before = app.player.sound
                    app.player.sound = mine
                }
                settled = sound
                app.joinedJam(hosting: hosting)
            }
            hear()
        case .members(let host, let members):
            let mine = you != self.host && you == host
            (self.host, self.members) = (host, members)
            if mine {
                sent = nil
                // Everyone's sound, as the last host had it.
                for (song, mix) in zip(app.queue, roomMixes) { if let mix, let member = owner[song.id] { mixes[member] = mix } }
                app.added = "The host left: you host the jam now"
            }
        case .control(let on, let adding): (control, self.adding) = (on, adding)
        case .state(let state):
            guard guest else { return }
            (by, owner) = (state.by, state.owner)
            last = state.tick
            roomMixes = state.mixes
            app.setRoomQueue(state.songs, index: state.index)
            hear()
            follow()
        case .tick(var tick):
            guard guest else { return }
            tick.speed = mix(of: tick.vid)?.speed ?? 1
            last = tick
            follow()
        case .asked(let from, let name, let command): if hosting { obey(command, from: from, name: name) }
        case .notice(let text): app.added = text
        case .reconnecting: reconnecting = welcomed
        case .closed(let why):
            let was = welcomed
            reset()
            if was { app.error = why } else { problem = why }
        }
    }

    // MARK: Sound

    /// Yours, for the songs you add: nil for songs as they are.
    var sound: SoundMix? { app.player.sound.isOriginal ? nil : app.player.sound }

    /// How the queue's song `i` sounds: as whoever added it listens, or the host for the host's own.
    func mix(at i: Int) -> SoundMix? {
        if guest { return roomMixes.indices.contains(i) ? roomMixes[i] : nil }
        guard app.queue.indices.contains(i), let member = owner[app.queue[i].id], member != you else { return sound }
        return mixes[member]
    }

    private func mix(of song: String) -> SoundMix? {
        if let i = app.index, app.queue.indices.contains(i), app.queue[i].id == song { return mix(at: i) }
        return app.queue.firstIndex { $0.id == song }.flatMap { mix(at: $0) }
    }

    /// Whose sound the song playing has, when it changes it.
    var soundOf: String? {
        guard active, let song = app.current, app.player.roomSound != nil else { return nil }
        let member = owner[song.id] ?? host
        return member == you ? "Your sound" : "\(members.first { $0.id == member }?.name ?? by[song.id] ?? "The host")'s sound"
    }

    /// The song playing gets its sound.
    func hear() {
        if active { app.player.join(app.index.flatMap { mix(at: $0) }) }
    }

    /// Your sound is told once it has been still for a moment, not at each step of a slider.
    private func settle() {
        guard active else { return }
        let now = sound
        if now != changing.to { changing = (now, Date()) }
        if now != settled, Date().timeIntervalSince(changing.since) > 0.4 { settled = now }
        if guest, !reconnecting, told != settled, let connection {
            told = settled
            Task { [settled] in await connection.request(.mix(settled)) }
        }
    }

    // MARK: Host

    /// The room hears of what changed; asked a few times a second.
    private func tell() {
        settle()
        hear()
        guard hosting, !reconnecting, let connection else { return }
        let from = max((app.index ?? 0) - 20, 0)
        let songs = Array(app.queue.dropFirst(from).prefix(120))
        let sounds = songs.indices.map { i -> SoundMix? in
            guard let member = owner[songs[i].id], member != you else { return settled }
            return mixes[member]
        }
        // On its way counts as playing: the others get it meanwhile.
        let tick = JamTick(vid: app.current?.id ?? "", at: app.player.position, playing: app.player.playing || app.loading,
                           speed: app.index.flatMap { sounds.indices.contains($0 - from) ? sounds[$0 - from]?.speed : nil } ?? 1)
        let ids = Set(songs.map(\.id))
        let state = JamState(songs: songs, index: max((app.index ?? 0) - from, 0), by: by.filter { ids.contains($0.key) }, owner: owner.filter { ids.contains($0.key) }, tick: tick, mixes: sounds)
        if let sent, sent.songs == state.songs, sent.index == state.index, sent.by == state.by, sent.mixes == state.mixes, sent.tick.vid == tick.vid, sent.tick.playing == tick.playing {
            if app.loading { return owed = true }
            guard owed || tick.outdates(sent.tick) else { return }
            self.sent?.tick = tick
            owed = false
            Task { await connection.send(tick) }
        } else {
            sent = state
            sentFrom = from
            owed = app.loading
            Task { await connection.send(state) }
        }
    }

    private func waiting(_ member: String) -> Int {
        app.queue.dropFirst((app.index ?? -1) + 1).filter { owner[$0.id] == member }.count
    }

    private func obey(_ command: JamCommand, from: String, name: String) {
        switch command {
        case .mix(let mix): mixes[from] = mix
        case .add(let song, let mix), .next(let song, let mix):
            mixes[from] = mix
            guard adding, waiting(from) < Self.mostWaiting else { return }
            var place = (app.index ?? -1) + 1
            if case .add = command, let index = app.index { place = Jam.place(in: app.queue, after: index, by: by) }
            by[song.id] = name
            owner[song.id] = from
            app.putInRoom(song, at: place)
            app.added = "\(name) added \(song.title)"
        case _ where !control: break
        case .toggle: app.toggle()
        case .skip: app.next()
        case .prev: app.previous()
        case .seek(let to): app.seek(to)
        case .jump(let i): if app.queue.indices.contains(sentFrom + i) { app.jump(sentFrom + i) }
        }
    }

    // MARK: Guest

    /// A guest's button: the host is asked instead.
    func ask(_ command: JamCommand) {
        guard guest, let connection else { return }
        switch command {
        case .add(let song, _), .next(let song, _):
            guard adding else { return app.added = "The host turned off adding songs" }
            guard waiting(you) < Self.mostWaiting else { return app.added = "\(Self.mostWaiting) of your songs are waiting already" }
            app.added = "Added to the jam: \(song.title)"
            // It goes with the song.
            (settled, told) = (sound, sound)
        default:
            guard control else { return app.added = "Only the host controls this jam" }
        }
        Task { await connection.request(command) }
    }

    /// Gets the music here to where the host is.
    func follow() {
        guard guest, let last, !last.vid.isEmpty else { return }
        if let ahead, ahead.was == last.vid, Date().timeIntervalSince(ahead.at) < 6 { return }
        ahead = nil
        app.followRoom(last)
    }

    /// The host's place, for a song that has just finished loading.
    func place(in id: String) -> JamTick? { guest && last?.vid == id ? last : nil }

    /// The song ended here: the next starts at once, and the host's word follows.
    func ended(_ id: String) { ahead = (id, Date()) }
}
