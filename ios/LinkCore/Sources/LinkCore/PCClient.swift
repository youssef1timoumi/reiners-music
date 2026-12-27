import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public enum LinkError: LocalizedError, Equatable {
    case notFound
    case unlinked
    /// No internet, for what this iPhone asks for itself.
    case offline
    case refused(String)

    public var errorDescription: String? {
        switch self {
        case .notFound: return "Can't reach your computer. Is Reiner's Music open, with Phone link on, on the same Wi-Fi?"
        case .unlinked: return "Your computer has a new code. Scan it to link again."
        case .offline: return "Can't reach YouTube. Is this iPhone online?"
        case .refused(let why): return why
        }
    }
}

/// Talks to Reiner's Music on the computer.
public actor PCClient {
    public nonisolated let link: PairLink
    /// Told to the computer, which offers this phone in its "Play on" while the app asks.
    private let name: String?
    /// What plays on the phone, told with each request (`report`).
    private var now: String?
    private let session: URLSession
    /// The address that answered last.
    private var found: String?

    public init(link: PairLink, name: String? = nil) {
        self.link = link
        self.name = name
        let config = URLSessionConfiguration.ephemeral
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        // A song the computer has to fetch first takes a while to start coming.
        config.timeoutIntervalForRequest = 120
        // A song trickling in for ever doesn't hold its place in the downloads: 10 minutes at most.
        config.timeoutIntervalForResource = 600
        session = URLSession(configuration: config)
    }

    public func state() async throws -> PCState { try await get("/v1/state", timeout: 5) }

    /// Whether it answers, whatever it says: a server's state is shorter than a computer's.
    public func reachable() async throws {
        _ = try await ask("GET", "/v1/state", timeout: 5)
    }

    // MARK: A server's account (signed in with Google)

    public func devices() async throws -> AccountDevices { try await get("/v1/devices", timeout: 10) }

    public func presence(_ now: DeviceNow) async throws {
        _ = try await ask("POST", "/v1/presence", body: JSONEncoder().encode(now), timeout: 10)
    }

    /// Commands sent to this device, waiting up to `wait` seconds for one.
    public func inbox(wait: Int) async throws -> [Delivered] {
        try JSONDecoder().decode([Delivered].self, from: await ask("GET", "/v1/inbox", ["wait": String(wait)], timeout: Double(wait) + 15))
    }

    public func send(_ command: DeviceCommand, to device: String) async throws {
        guard device.allSatisfy({ $0.isHexDigit }) else { throw LinkError.notFound }
        _ = try await ask("POST", "/v1/devices/\(device)/cmd", body: JSONEncoder().encode(command), timeout: 15)
    }

    public func signOut() async throws {
        _ = try await ask("POST", "/v1/account/signout", timeout: 10)
    }
    public func library() async throws -> Library { try await get("/v1/library") }
    /// YouTube Music's Home. Older versions of the desktop app have none.
    public func home() async throws -> Home { try await get("/v1/home") }
    public func downloads() async throws -> [Song] { try await get("/v1/downloads") }
    /// Playlists and albums downloaded on the computer. Older versions of the desktop app have none.
    public func offline() async throws -> [OfflineList] { try await get("/v1/offline") }
    public func lyrics(_ song: Song) async throws -> Lyrics {
        var query = ["id": song.id, "title": song.title, "artist": song.artist]
        if let album = song.album { query["album"] = album }
        if let duration = song.duration { query["duration"] = String(duration) }
        return try await get("/v1/lyrics", query, timeout: 40)
    }
    public func search(_ text: String) async throws -> [Song] { try await get("/v1/search", ["q": text]) }
    public func list(_ card: ListCard) async throws -> SongList { try await get("/v1/list", ["kind": card.kind, "id": card.id]) }

    // MARK: Playlists

    /// A new private playlist on the computer's account.
    public func makePlaylist(_ title: String, songs: [Song]) async throws {
        struct New: Encodable { var title: String; var songs: [Song] }
        _ = try await change("", JSONEncoder().encode(New(title: title, songs: songs)))
    }

    /// False when some are in it already, and none were added; `again` adds them anyway.
    public func add(_ songs: [Song], to list: String, again: Bool) async throws -> Bool {
        struct Add: Encodable { var songs: [Song]; var again: Bool }
        struct Done: Decodable { var duplicates: Bool? }
        let data = try await change("/\(Self.safe(list))/add", JSONEncoder().encode(Add(songs: songs, again: again)))
        return try JSONDecoder().decode(Done.self, from: data).duplicates != true
    }

    /// Without its `entry`, the song goes wherever it is in the playlist.
    public func remove(_ song: Song, entry: String?, from list: String) async throws {
        struct Remove: Encodable { var id: String; var entry: String? }
        _ = try await change("/\(Self.safe(list))/remove", JSONEncoder().encode(Remove(id: song.id, entry: entry)))
    }

    public func rename(_ list: String, to title: String) async throws {
        _ = try await change("/\(Self.safe(list))/rename", JSONEncoder().encode(["title": title]))
    }

    /// A new picture for one of the account's own playlists: the computer makes it square
    /// and gives it to YouTube Music.
    public func setCover(_ list: String, jpeg: Data) async throws {
        _ = try await change("/\(Self.safe(list))/cover", jpeg)
    }

    public func delete(_ list: String) async throws {
        _ = try await change("/\(Self.safe(list))/delete", Data("{}".utf8))
    }

    /// The computer's sound cards, and speakers on its network. Older versions of the desktop app have none.
    public func outputs() async throws -> Outputs { try await get("/v1/outputs", timeout: 10) }

    private func change(_ path: String, _ body: Data) async throws -> Data {
        do {
            return try await ask("POST", "/v1/playlists" + path, body: body, timeout: 30)
        } catch LinkError.refused("no such thing") {
            throw LinkError.refused("Update Reiner's Music on your computer to change playlists from here.")
        }
    }

    private static func safe(_ id: String) -> String {
        id.filter { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
    }

    /// The song's .m4a.
    public func song(_ id: String) async throws -> Data {
        let data = try await ask("GET", "/v1/song/\(id)", timeout: 120)
        guard data.count > 8, data[data.startIndex + 4 ..< data.startIndex + 8].elementsEqual("ftyp".utf8) else {
            throw LinkError.refused("That isn't a song.")
        }
        return data
    }

    /// Where the music plays and what it is, for the computer: while it's this phone, the
    /// computer's buttons work the phone.
    public func report(here: Bool, song: Song?, seconds: Double, playing: Bool) {
        var parts = URLComponents()
        parts.queryItems = [
            URLQueryItem(name: "out", value: here ? "phone" : "computer"),
            URLQueryItem(name: "id", value: song?.id ?? ""),
            URLQueryItem(name: "title", value: String((song?.title ?? "").prefix(200))),
            URLQueryItem(name: "artist", value: String((song?.artist ?? "").prefix(200))),
            URLQueryItem(name: "pos", value: String(Int(max(seconds, 0) * 1000))),
            URLQueryItem(name: "play", value: playing ? "1" : "0"),
        ]
        // For the computer to show it with its cover and length.
        if let length = song?.duration { parts.queryItems?.append(URLQueryItem(name: "dur", value: String(length))) }
        if let cover = song?.cover, cover.count <= 500 { parts.queryItems?.append(URLQueryItem(name: "cover", value: cover)) }
        // A plus stays a plus: the computer reads it as a space otherwise.
        now = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
    }

    public func send(_ command: Command) async throws {
        _ = try await ask("POST", "/v1/cmd", body: JSONSerialization.data(withJSONObject: command.json), timeout: 5)
    }

    /// Play these on the computer.
    public func play(_ songs: [Song], index: Int, at seconds: Double) async throws {
        struct Play: Encodable {
            var songs: [Song]
            var index: Int
            var position_ms: Int
        }
        let play = Play(songs: songs, index: index, position_ms: Int(max(seconds, 0) * 1000))
        _ = try await ask("POST", "/v1/play", body: JSONEncoder().encode(play), timeout: 10)
    }

    /// Sends `songs` to Discord, through Reiner's Music here, with the key Reiner's AI gave.
    public func discordPlay(key: String, guild: String, channel: String, name: String, title: String, songs: [Song]) async throws {
        struct Ask: Encodable { var key, guild, channel, name, title: String; var songs: [Song] }
        let body = try JSONEncoder().encode(Ask(key: key, guild: guild, channel: channel, name: name, title: title, songs: songs))
        _ = try await ask("POST", "/v1/discord/play", body: body, timeout: 20)
    }

    /// Whether the songs are still being sent from here, and what went wrong.
    public func discordStatus(key: String) async throws -> DiscordSending {
        let body = try JSONEncoder().encode(["key": key])
        return try JSONDecoder().decode(DiscordSending.self, from: await ask("POST", "/v1/discord/status", body: body, timeout: 10))
    }

    private func get<T: Decodable>(_ path: String, _ query: [String: String] = [:], timeout: Double = 30) async throws -> T {
        try JSONDecoder().decode(T.self, from: await ask("GET", path, query, timeout: timeout))
    }

    private func ask(_ method: String, _ path: String, _ query: [String: String] = [:], body: Data? = nil, timeout: Double) async throws -> Data {
        let host = try await host()
        do {
            return try await ask(host, method, path, query, body: body, timeout: timeout)
        } catch let e as URLError {
            if e.code == .cancelled { throw CancellationError() }
            // It may be at another address now: looked for again next time.
            found = nil
            throw LinkError.notFound
        }
    }

    private func ask(_ host: String, _ method: String, _ path: String, _ query: [String: String], body: Data?, timeout: Double) async throws -> Data {
        var url: URLComponents
        if let base = link.base, let on = URLComponents(string: base) {
            // A server on the internet: HTTPS, under its path.
            url = on
            url.path = on.path + path
        } else {
            url = URLComponents()
            url.scheme = "http"
            url.host = host
            url.port = link.port
            url.path = path
        }
        if !query.isEmpty {
            url.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
            // A plus stays a plus: the computer reads it as a space otherwise.
            url.percentEncodedQuery = url.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        }
        guard let full = url.url else { throw LinkError.notFound }
        var request = URLRequest(url: full, timeoutInterval: timeout)
        request.httpMethod = method
        request.httpBody = body
        request.setValue("Bearer \(link.token)", forHTTPHeaderField: "Authorization")
        if let name = name?.addingPercentEncoding(withAllowedCharacters: .alphanumerics) {
            request.setValue(name, forHTTPHeaderField: "X-Phone-Name")
        }
        if let now { request.setValue(now, forHTTPHeaderField: "X-Phone-Now") }
        let (data, response) = try await session.data(for: request)
        switch (response as? HTTPURLResponse)?.statusCode {
        case 200: return data
        case 401: throw LinkError.unlinked
        default:
            struct Why: Decodable { var error: String }
            throw LinkError.refused((try? JSONDecoder().decode(Why.self, from: data))?.error ?? "Your computer couldn't do that.")
        }
    }

    /// The first of the computer's addresses to answer, all asked at once.
    private func host() async throws -> String {
        if let found { return found }
        let answer = await withTaskGroup(of: Result<String, LinkError>.self) { group in
            for host in link.hosts {
                group.addTask {
                    do {
                        _ = try await self.ask(host, "GET", "/v1/state", [:], body: nil, timeout: 4)
                        return .success(host)
                    } catch {
                        return .failure(error as? LinkError ?? .notFound)
                    }
                }
            }
            var why = LinkError.notFound
            for await result in group {
                switch result {
                case .success(let host):
                    group.cancelAll()
                    return Result<String, LinkError>.success(host)
                case .failure(let e):
                    if e != .notFound { why = e }
                }
            }
            return .failure(why)
        }
        let host = try answer.get()
        found = host
        return host
    }
}
