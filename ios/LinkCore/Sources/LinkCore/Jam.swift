import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// Jam: listening together. A relay passes small messages between the one who hosts and
// everyone else; no music goes through it, each gets the songs themself. The same messages
// as the desktop app's `jam.rs`: update them together.

public enum Jam {
    static let alphabet = "ABCDEFGHJKMNPQRSTUVWXYZ23456789"

    public static func newCode() -> String { String((0 ..< 6).map { _ in alphabet.randomElement()! }) }

    /// "abc-234", "JMABC234" or a link, as typed or pasted: the code in it.
    public static func code(in text: String) -> String? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let items = URLComponents(string: text)?.queryItems, let c = items.first(where: { $0.name == "c" })?.value { return code(in: c) }
        var c = text.uppercased().filter { !$0.isWhitespace && $0 != "-" }
        if c.count == 8, c.hasPrefix("JM") { c = String(c.dropFirst(2)) }
        return c.count == 6 && c.allSatisfy(alphabet.contains) ? c : nil
    }

    public static func link(_ code: String) -> URL { URL(string: "https://music.reinersbot.space/jam/?c=\(code)")! }

    /// Pictures only from where YouTube's are: an address someone else in the room sends is asked for by this iPhone.
    static func isPicture(_ url: String) -> Bool {
        guard url.hasPrefix("https://"), let host = url.dropFirst(8).split(whereSeparator: { "/?#".contains($0) }).first,
              host.utf8.allSatisfy({ ($0 >= 97 && $0 <= 122) || ($0 >= 65 && $0 <= 90) || ($0 >= 48 && $0 <= 57) || $0 == 46 || $0 == 45 }) else { return false }
        return ["ytimg.com", "googleusercontent.com", "ggpht.com"].contains { host == $0 || host.hasSuffix("." + $0) }
    }

    /// Where someone else's song goes in the host's queue: after the one playing and the others' songs.
    public static func place(in queue: [Song], after index: Int, by: [String: String]) -> Int {
        var at = index + 1
        while at < queue.count, by[queue[at].id] != nil { at += 1 }
        return min(at, queue.count)
    }
}

public struct JamMember: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var name: String
}

/// A song as the desktop app writes it.
struct JamTrack: Codable, Equatable {
    struct Named: Codable, Equatable { var name: String; var id: String? }
    struct Thumb: Codable, Equatable { var url: String; var width: Int; var height: Int }
    var id: String
    var title: String
    var artists: [Named]
    var album: Named?
    var duration: Int?
    var thumbs: [Thumb]

    init(_ song: Song) {
        id = song.id
        title = song.title
        artists = song.artist.isEmpty ? [] : [Named(name: song.artist)]
        album = song.album.map { Named(name: $0) }
        duration = song.duration
        thumbs = song.cover.flatMap { Jam.isPicture($0) ? [Thumb(url: $0, width: 544, height: 544)] : nil } ?? []
    }

    /// Nil when it isn't a YouTube song: its id names files here.
    var song: Song? {
        guard YouTube.isVideoID(id) else { return nil }
        let cover = thumbs.filter { Jam.isPicture($0.url) }.max { $0.width < $1.width }?.url
        return Song(id: id, title: String(title.prefix(300)), artist: String(artists.map(\.name).joined(separator: ", ").prefix(300)),
                    album: album.map { String($0.name.prefix(300)) }, duration: duration.flatMap { (0 ... 86400).contains($0) ? $0 : nil },
                    cover: cover.map { YouTubeReader.sized($0, 544) })
    }
}

/// Where the host is in the song, and when that was.
public struct JamTick: Equatable, Sendable {
    public var vid: String
    /// Seconds.
    public var at: Double
    public var playing: Bool
    public var when: Date
    /// How fast it moves on: the song's sound says (`JamState.mixes`).
    public var speed: Double

    public init(vid: String, at: Double, playing: Bool, when: Date = Date(), speed: Double = 1) {
        self.speed = speed
        self.vid = vid
        self.at = at
        self.playing = playing
        self.when = when
    }

    public func position(_ now: Date = Date()) -> Double { playing ? at + max(now.timeIntervalSince(when), 0) * speed : at }

    /// Whether what the others were told no longer says where this is: a seek, a pause, or it's been a while.
    public func outdates(_ sent: JamTick, now: Date = Date()) -> Bool {
        vid != sent.vid || playing != sent.playing || abs(sent.position(now) - at) > 1.5 || (playing && now.timeIntervalSince(sent.when) >= 15)
    }
}

/// What the host plays: the songs around the one playing, and who added which.
public struct JamState: Equatable, Sendable {
    public var songs: [Song]
    public var index: Int
    /// Song id: the name, and the member, that added it.
    public var by: [String: String]
    public var owner: [String: String]
    public var tick: JamTick
    /// How each song sounds, as whoever added it listens: one for each, or none at all.
    public var mixes: [SoundMix?]

    public init(songs: [Song], index: Int, by: [String: String], owner: [String: String], tick: JamTick, mixes: [SoundMix?] = []) {
        self.mixes = mixes.count == songs.count && mixes.contains { $0 != nil } ? mixes : []
        self.songs = songs
        self.index = index
        self.by = by
        self.owner = owner
        self.tick = tick
    }
}

public enum JamCommand: Equatable, Sendable {
    /// With the sound of whoever asks, for all their songs: nil for songs as they are.
    case add(Song, SoundMix?), next(Song, SoundMix?)
    /// Their sound changed.
    case mix(SoundMix?)
    case toggle, skip, prev
    /// Seconds.
    case seek(Double)
    case jump(Int)
}

public enum JamEvent: Equatable, Sendable {
    case welcome(you: String, host: String, control: Bool, adding: Bool, members: [JamMember])
    case members(host: String, [JamMember])
    case control(Bool, adding: Bool)
    case state(JamState)
    case tick(JamTick)
    case asked(from: String, name: String, JamCommand)
    /// Something that couldn't be done, and the jam goes on.
    case notice(String)
    case reconnecting
    /// It's over, and why, if it wasn't left from here.
    case closed(String?)
}

/// The messages, to and from the relay.
enum JamWire {
    struct State: Codable {
        /// Left out of the ones in a welcome.
        var t: String? = "state"
        var queue: [JamTrack]
        var index: Int
        var by: [String: String]?
        var owner: [String: String]?
        var mixes: [SoundMix?]?
        var vid: String
        var pos: Double
        var playing: Bool
        var ts: Double?
    }
    struct Tick: Codable {
        var t: String? = "tick"
        var vid: String
        var pos: Double
        var playing: Bool
        var ts: Double?
    }
    struct Command: Codable {
        var k: String
        var track: JamTrack?
        var pos: Double?
        var index: Int?
        var mix: SoundMix?
    }
    struct Request: Codable { var t = "req"; var cmd: Command }
    struct Control: Codable { var t = "control"; var on: Bool; var queue: Bool }
    struct Kind: Decodable { var t: String }
    struct Welcome: Decodable {
        var you: String, host: String, control: Bool, queue: Bool?, members: [JamMember], state: State?, tick: Tick?, now: Double
    }
    struct Members: Decodable { var host: String, members: [JamMember] }
    struct Controls: Decodable { var on: Bool, queue: Bool? }
    struct Asked: Decodable { var from: String, name: String, cmd: Command }
    struct Pong: Decodable { var c: Double, s: Double }
    struct Problem: Decodable { var code: String, msg: String? }

    static func state(_ s: JamState) -> State {
        State(queue: s.songs.map(JamTrack.init), index: s.index, by: s.by, owner: s.owner, mixes: s.mixes.isEmpty ? nil : s.mixes, vid: s.tick.vid, pos: (s.tick.at * 1000).rounded(), playing: s.tick.playing)
    }

    static func command(_ c: JamCommand) -> Command {
        switch c {
        case .add(let song, let mix): Command(k: "add", track: JamTrack(song), mix: mix)
        case .next(let song, let mix): Command(k: "next", track: JamTrack(song), mix: mix)
        case .mix(let mix): Command(k: "mix", mix: mix)
        case .toggle: Command(k: "toggle")
        case .skip: Command(k: "skip")
        case .prev: Command(k: "prev")
        case .seek(let s): Command(k: "seek", pos: (max(s, 0) * 1000).rounded())
        case .jump(let i): Command(k: "jump", index: max(i, 0))
        }
    }

    static func read(_ c: Command) -> JamCommand? {
        switch c.k {
        case "add": c.track?.song.map { .add($0, c.mix) }
        case "next": c.track?.song.map { .next($0, c.mix) }
        case "mix": .mix(c.mix)
        case "toggle": .toggle
        case "skip": .skip
        case "prev": .prev
        case "seek": c.pos.flatMap(seconds).map(JamCommand.seek)
        case "jump": c.index.flatMap { (0 ..< 100_000).contains($0) ? .jump($0) : nil }
        default: nil
        }
    }

    /// Milliseconds, as seconds: nil when it couldn't be a place in a song.
    static func seconds(_ ms: Double) -> Double? { ms.isFinite && ms >= 0 && ms < 86_400_000 ? ms / 1000 : nil }

    /// `ahead`: how far the relay's clock is ahead of this one, in ms.
    static func tick(vid: String, pos: Double, playing: Bool, ts: Double?, ahead: Double) -> JamTick? {
        guard vid.isEmpty || YouTube.isVideoID(vid), let at = seconds(pos) else { return nil }
        let now = Date()
        let age = ts.map { min(max(now.timeIntervalSince1970 * 1000 + ahead - $0, 0), 60_000) } ?? 0
        return JamTick(vid: vid, at: at, playing: playing, when: now.addingTimeInterval(-age / 1000))
    }

    /// One bad song drops the whole state: its index counts its queue.
    static func state(_ s: State, ahead: Double) -> JamState? {
        let songs = s.queue.compactMap(\.song)
        guard songs.count == s.queue.count, songs.count <= 1000, var tick = tick(vid: s.vid, pos: s.pos, playing: s.playing, ts: s.ts, ahead: ahead) else { return nil }
        let index = songs.isEmpty ? 0 : min(max(s.index, 0), songs.count - 1)
        let mixes = s.mixes ?? []
        if mixes.count == songs.count, let i = songs.indices.contains(index) && songs[index].id == s.vid ? index : songs.firstIndex(where: { $0.id == s.vid }) {
            tick.speed = mixes[i]?.speed ?? 1
        }
        return JamState(songs: songs, index: index, by: s.by ?? [:], owner: s.owner ?? [:], tick: tick, mixes: mixes)
    }
}

/// A place in a room, kept through short losses of connection.
public actor JamConnection {
    public nonisolated let code: String
    public nonisolated let events: AsyncStream<JamEvent>
    private let tell: AsyncStream<JamEvent>.Continuation
    private let relay: URL
    private let name: String
    private var create: Bool
    private var socket: URLSessionWebSocketTask?
    private var left = false
    private var runner: Task<Void, Never>?
    /// How far the relay's clock is ahead, and how quick the answer that told it was.
    private var ahead = 0.0
    private var quickest = Double.infinity
    private var heard = Date()

    public init(relay: URL, code: String, create: Bool, name: String) {
        self.relay = relay
        self.code = code
        self.create = create
        self.name = name
        (events, tell) = AsyncStream.makeStream()
    }

    public func start() {
        guard runner == nil else { return }
        runner = Task { await run() }
    }

    public func send(_ state: JamState) { send(JamWire.state(state)) }
    public func send(_ tick: JamTick) { send(JamWire.Tick(vid: tick.vid, pos: (tick.at * 1000).rounded(), playing: tick.playing)) }
    public func request(_ command: JamCommand) { send(JamWire.Request(cmd: JamWire.command(command))) }
    public func allow(control: Bool, adding: Bool) { send(JamWire.Control(on: control, queue: adding)) }

    /// `end`: for everyone, as the host.
    public func leave(end: Bool = false) async {
        guard !left else { return }
        left = true
        if let socket {
            try? await socket.send(.string(end ? #"{"t":"end"}"# : #"{"t":"bye"}"#))
            socket.cancel(with: .normalClosure, reason: nil)
        }
        runner?.cancel()
        tell.yield(.closed(nil))
        tell.finish()
    }

    private func send(_ message: some Encodable) {
        guard let socket, let data = try? JSONEncoder().encode(message) else { return }
        // Lost with the connection: the state is sent again after coming back.
        socket.send(.string(String(decoding: data, as: UTF8.self))) { _ in }
    }

    private enum End { case refused(String), dropped }

    private func run() async {
        var tries = 0
        while !left {
            let began = Date()
            let end = await session()
            if left { return }
            if Date().timeIntervalSince(began) > 120 { tries = 0 }
            tries += 1
            switch end {
            case .refused(let why): return finish(why)
            case .dropped where tries > 6: return finish("The connection to the jam was lost.")
            case .dropped:
                // The room waits a few minutes for someone to come back.
                if welcomed { create = false }
                tell.yield(.reconnecting)
                try? await Task.sleep(nanoseconds: UInt64(tries) * 2_000_000_000)
            }
        }
    }

    private var welcomed = false

    private func finish(_ why: String?) {
        left = true
        tell.yield(.closed(why))
        tell.finish()
    }

    private func session() async -> End {
        var url = URLComponents(url: relay.appendingPathComponent("jam/\(code)"), resolvingAgainstBaseURL: false)!
        url.queryItems = [URLQueryItem(name: "create", value: create ? "1" : "0"), URLQueryItem(name: "name", value: name), URLQueryItem(name: "v", value: "1")]
        url.percentEncodedQuery = url.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        let socket = session.webSocketTask(with: url.url!)
        socket.maximumMessageSize = 1 << 20
        self.socket = socket
        heard = Date()
        socket.resume()
        let alive = Task { await keepAlive(socket) }
        defer {
            alive.cancel()
            self.socket = nil
            socket.cancel(with: .goingAway, reason: nil)
        }
        #if canImport(FoundationNetworking)
        var part = ""
        #endif
        while !left {
            guard let message = try? await socket.receive() else { return .dropped }
            heard = Date()
            guard case .string(let got) = message, got != "pong" else { continue }
            #if canImport(FoundationNetworking)
            // Linux (the tests) gives a long message in parts.
            let text = part + got
            part = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) == nil && text.utf8.count < 1 << 20 ? text : ""
            if !part.isEmpty { continue }
            #else
            let text = got
            #endif
            if let end = take(Data(text.utf8)) { return end }
        }
        return .dropped
    }

    /// Nothing heard for a minute, or no welcome in 10 s: it's gone.
    private func keepAlive(_ socket: URLSessionWebSocketTask) async {
        let began = Date()
        var pinged = Date()
        let before = welcomes
        while !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            let now = Date()
            if now.timeIntervalSince(heard) > 60 || (welcomes == before && now.timeIntervalSince(began) > 10) { return socket.cancel(with: .goingAway, reason: nil) }
            if now.timeIntervalSince(pinged) > 25 {
                pinged = now
                socket.send(.string("ping")) { _ in }
            }
        }
    }

    private var welcomes = 0

    /// A few asks for the relay's time: the quickest answer is the truest.
    private func syncClock() {
        Task {
            for _ in 0 ..< 5 {
                send(["t": Ping.t("ping"), "c": .c(Date().timeIntervalSince1970 * 1000)])
                try? await Task.sleep(nanoseconds: 200_000_000)
            }
        }
    }

    private enum Ping: Encodable {
        case t(String), c(Double)
        func encode(to encoder: Encoder) throws {
            var to = encoder.singleValueContainer()
            switch self {
            case .t(let s): try to.encode(s)
            case .c(let n): try to.encode(Int64(n))
            }
        }
    }

    /// What the others sent is checked before anything uses it; anything odd is dropped.
    private func take(_ data: Data) -> End? {
        func read<T: Decodable>(_ type: T.Type) -> T? { try? JSONDecoder().decode(type, from: data) }
        switch read(JamWire.Kind.self)?.t {
        case "welcome":
            guard let m = read(JamWire.Welcome.self) else { return .refused("The jam's relay gave an answer this app doesn't know.") }
            // A first guess until the pings answer.
            ahead = m.now - Date().timeIntervalSince1970 * 1000
            quickest = .infinity
            welcomed = true
            welcomes += 1
            create = false
            tell.yield(.welcome(you: m.you, host: m.host, control: m.control, adding: m.queue ?? true, members: m.members))
            if let s = m.state.flatMap({ JamWire.state($0, ahead: ahead) }) { tell.yield(.state(s)) }
            if let t = m.tick, let tick = JamWire.tick(vid: t.vid, pos: t.pos, playing: t.playing, ts: t.ts, ahead: ahead) { tell.yield(.tick(tick)) }
            syncClock()
        case "members": if let m = read(JamWire.Members.self) { tell.yield(.members(host: m.host, m.members)) }
        case "control": if let m = read(JamWire.Controls.self) { tell.yield(.control(m.on, adding: m.queue ?? true)) }
        case "state": if let s = read(JamWire.State.self).flatMap({ JamWire.state($0, ahead: ahead) }) { tell.yield(.state(s)) }
        case "tick":
            if let t = read(JamWire.Tick.self), let tick = JamWire.tick(vid: t.vid, pos: t.pos, playing: t.playing, ts: t.ts, ahead: ahead) { tell.yield(.tick(tick)) }
        case "req": if let m = read(JamWire.Asked.self), let c = JamWire.read(m.cmd) { tell.yield(.asked(from: m.from, name: String(m.name.prefix(32)), c)) }
        case "pong":
            guard let m = read(JamWire.Pong.self) else { break }
            let took = Date().timeIntervalSince1970 * 1000 - m.c
            if took >= 0, took < quickest {
                quickest = took
                ahead = m.s - (m.c + took / 2)
            }
        case "ended": return .refused("The host ended the jam.")
        case "error":
            guard let m = read(JamWire.Problem.self) else { break }
            switch m.code {
            case "not_found": return .refused("There's no jam with that code. It may have ended.")
            case "taken": return .refused("That code is in use. Start again for a new one.")
            case "full": return .refused("This jam is full.")
            case "rate": tell.yield(.notice("Slow down a little."))
            case "denied": tell.yield(.notice("Only the host can do that."))
            // A relay from before something here: not for anyone to read.
            case "bad": break
            default: tell.yield(.notice("The jam couldn't do that."))
            }
        default: break
        }
        return nil
    }
}
