import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// YouTube Music, asked by this iPhone itself: no computer and no server.
///
/// Songs, search and lyrics are asked for signed out, so none of that touches an account.
/// What's yours (Home, your library, private playlists) goes through `signedIn`, the app's
/// hidden browser, when there's a sign-in.
public final class YouTube: MusicSource {
    /// Asks an endpoint of YouTube Music's as the signed-in account; nil when nobody is.
    public typealias Ask = @Sendable (_ endpoint: String, _ body: [String: String]) async throws -> Data?
    private let signedIn: Ask
    private let session: URLSession
    private let visitor = Visitor()

    /// Kept for the app's life, so YouTube sees one visitor, not one for each song.
    private actor Visitor {
        var id: String?
        func keep(_ new: String) { id = new }
    }

    public init(signedIn: @escaping Ask = { _, _ in nil }) {
        self.signedIn = signedIn
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 120
        session = URLSession(configuration: config)
    }

    public static func isVideoID(_ id: String) -> Bool {
        id.utf8.count == 11 && id.utf8.allSatisfy { ($0 >= 48 && $0 <= 57) || ($0 >= 65 && $0 <= 90) || ($0 >= 97 && $0 <= 122) || $0 == 45 || $0 == 95 }
    }

    // MARK: Pages

    public func home() async throws -> Home {
        var part = YouTubeReader.home(try await ask("browse", ["browseId": "FEmusic_home"]))
        var shelves = part.shelves, parts = 1
        while let more = part.more, parts < 4 {
            // What's here already is worth showing if the rest doesn't come.
            guard let v = try? await ask("browse", ["continuation": more]) else { break }
            part = YouTubeReader.home(v)
            shelves += part.shelves
            parts += 1
        }
        var titles = Set<String>()
        return Home(shelves: shelves.filter { titles.insert($0.title).inserted })
    }

    public func library() async throws -> Library {
        async let playlists = grid("4qmFsgIrEhdGRW11c2ljX2xpa2VkX3BsYXlsaXN0cxoQZ2dNR0tnUUlBQkFCb0FZQg%3D%3D")
        async let albums = try? grid("4qmFsgIoEhRGRW11c2ljX2xpa2VkX2FsYnVtcxoQZ2dNR0tnUUlBQkFCb0FZQg%3D%3D")
        return Library(playlists: try await playlists, albums: await albums ?? [])
    }

    private func grid(_ start: String) async throws -> [ListCard] {
        var cards: [ListCard] = [], token: String? = start, pages = 0
        while let t = token, pages < 100 {
            guard let data = try await signedIn("browse", ["continuation": t]) else {
                throw LinkError.refused("Sign in to YouTube Music in Settings to see your library here.")
            }
            let (more, next) = YouTubeReader.grid(try JSON(data: data))
            cards += more
            token = more.isEmpty ? nil : next
            pages += 1
        }
        return cards
    }

    public func offline() async throws -> [OfflineList] { [] }

    public func search(_ text: String) async throws -> [Song] {
        YouTubeReader.search(try await plain("search", ["query": text, "params": Self.songsOnly]))
    }

    public func list(_ card: ListCard) async throws -> SongList {
        if card.kind == "album" {
            guard let album = YouTubeReader.album(try await plain("browse", ["browseId": card.id])) else {
                throw LinkError.refused("YouTube Music returned an empty album.")
            }
            return album
        }
        let v = try await ask("browse", ["browseId": card.id.hasPrefix("VL") ? card.id : "VL" + card.id])
        guard v["contents"].exists else { throw LinkError.refused("This playlist is private. Sign in to YouTube Music in Settings to open it.") }
        var page = YouTubeReader.playlist(v)
        var songs = page.songs, entries = page.entries
        // A mix goes on without end.
        let limit = card.id.hasPrefix("RD") ? YouTubeReader.count(v) ?? 500 : 20000
        while let more = page.more, songs.count < limit {
            page = YouTubeReader.playlist(try await ask("browse", ["continuation": more]))
            if page.songs.isEmpty { break }
            songs += page.songs
            entries += page.entries
        }
        return SongList(title: YouTubeReader.title(v), songs: Array(songs.prefix(limit)), entries: Array(entries.prefix(limit)))
    }

    /// The account's name, in what `account/account_menu` answers.
    public static func accountName(in data: Data) -> String? { (try? JSON(data: data)).flatMap(YouTubeReader.accountName) }

    public func reachable() async throws { _ = try await visitorID(fresh: true) }

    // MARK: Lyrics

    /// LRCLIB's, which can follow the song, else YouTube Music's own, which has many songs
    /// LRCLIB lacks.
    public func lyrics(_ song: Song) async throws -> Lyrics {
        var problem: Error?
        for (title, artist) in LRCLib.tries(song) {
            do {
                let found = try await lrclib(title, artist, seconds: song.duration)
                if !found.lines.isEmpty { return found }
            } catch {
                try Task.checkCancellation()
                problem = error
                break
            }
        }
        if Self.isVideoID(song.id) {
            do {
                if let own = try await ownLyrics(song.id) { return own }
            } catch {
                try Task.checkCancellation()
                problem = problem ?? error
            }
        }
        if let problem { throw problem }
        return Lyrics(lines: [])
    }

    func ownLyrics(_ id: String) async throws -> Lyrics? {
        guard let page = YouTubeReader.lyricsPage(try await plain("next", ["videoId": id])) else { return nil }
        return YouTubeReader.lyrics(try await plain("browse", ["browseId": page]))
    }

    private func lrclib(_ title: String, _ artist: String, seconds: Int?) async throws -> Lyrics {
        var url = URLComponents(string: "https://lrclib.net/api/search")!
        url.queryItems = [URLQueryItem(name: "track_name", value: title), URLQueryItem(name: "artist_name", value: artist)]
        url.percentEncodedQuery = url.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        var request = URLRequest(url: url.url!, timeoutInterval: 10)
        // LRCLIB asks apps to say what they are.
        request.setValue("reiners-music (https://github.com/youssef1timoumi/reiners-music)", forHTTPHeaderField: "User-Agent")
        return try LRCLib.pick(try await load(request), seconds: seconds)
    }

    // MARK: Songs

    /// The ways a song is asked for, as in the desktop app's `innertube.rs`: update them together.
    /// The second is refused part of the way through many songs (December 2026).
    private struct Client { var name, id, version, agent, model, os, osVersion: String }
    private static let clients = [
        Client(name: "IOS_PRODUCER", id: "92", version: "0.147.945",
               agent: "com.google.ios.youtubeproducer/0.147.945 (iPhone16,2; U; CPU iOS 18_3_2 like Mac OS X;)",
               model: "iPhone16,2", os: "iPhone", osVersion: "18.3.2.22D82"),
        Client(name: "VISIONOS", id: "101", version: "1.02",
               agent: "Mozilla/5.0 (Macintosh; Intel Mac OS X 15_7_3) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15",
               model: "RealityDevice17,1", os: "visionOS", osVersion: "26.5.23O471"),
    ]

    public func song(_ id: String) async throws -> Data {
        guard Self.isVideoID(id) else { throw LinkError.refused("That isn't a song.") }
        var why: Error?
        for client in Self.clients {
            do {
                return try await song(id, as: client)
            } catch let e where e is CancellationError || e as? LinkError == .offline {
                throw e
            } catch {
                why = why ?? error
            }
        }
        throw why!
    }

    private func song(_ id: String, as client: Client) async throws -> Data {
        let visitor = try await visitorID()
        let about: [String: Any] = [
            "clientName": client.name, "clientVersion": client.version, "deviceMake": "Apple", "deviceModel": client.model,
            "userAgent": client.agent, "osName": client.os, "osVersion": client.osVersion, "hl": "en", "gl": "US", "visitorData": visitor,
        ]
        let body: [String: Any] = ["context": ["client": about], "videoId": id, "contentCheckOk": true, "racyCheckOk": true]
        let v = try JSON(data: try await post("https://www.youtube.com/youtubei/v1/player?prettyPrint=false", body, [
            "User-Agent": client.agent, "X-YouTube-Client-Name": client.id, "X-YouTube-Client-Version": client.version,
            "X-Goog-Visitor-Id": visitor, "Origin": "https://www.youtube.com",
        ]))
        guard v["playabilityStatus"]["status"].string == "OK" else {
            throw LinkError.refused("YouTube won't give this song: \(v["playabilityStatus"]["reason"].string ?? "no reason given")")
        }
        let formats = v["streamingData"]["adaptiveFormats"].list
        guard let format = Self.audio(formats, 140) ?? Self.audio(formats, 139), let link = format["url"].string, let url = URL(string: link),
              url.scheme == "https", let size = format["contentLength"].string.flatMap(Int.init), size > 0, size < 500_000_000 else {
            throw LinkError.refused("YouTube has no file of this song the iPhone can play.")
        }
        let data = try await pieces(url, size: size, agent: client.agent)
        guard data.count > 8, data[data.startIndex + 4 ..< data.startIndex + 8].elementsEqual("ftyp".utf8) else { throw LinkError.refused("That isn't a song.") }
        return PlainM4A.make(data) ?? data
    }

    /// The format in the song's own language: a dubbed video lists each one once a language.
    private static func audio(_ formats: [JSON], _ itag: Double) -> JSON? {
        let same = formats.filter { $0["itag"].number == itag }
        return same.first { $0["audioTrack"]["displayName"].string?.contains("original") == true }
            ?? same.first { $0["audioTrack"]["audioIsDefault"].raw as? Bool == true } ?? same.first
    }

    /// The file, a few pieces at a time: YouTube sends one long request slowly.
    private func pieces(_ url: URL, size: Int, agent: String) async throws -> Data {
        let piece = 1 << 20
        let starts = Array(stride(from: 0, to: size, by: piece))
        return try await withThrowingTaskGroup(of: (Int, Data).self) { group in
            var got = [Data?](repeating: nil, count: starts.count), next = 0
            func more() {
                guard next < starts.count else { return }
                let i = next, from = starts[i], to = min(from + piece, size) - 1
                next += 1
                group.addTask {
                    var request = URLRequest(url: url, timeoutInterval: 30)
                    request.setValue(agent, forHTTPHeaderField: "User-Agent")
                    request.setValue("bytes=\(from)-\(to)", forHTTPHeaderField: "Range")
                    var tries = 0
                    while true {
                        do {
                            let data = try await self.load(request)
                            guard data.count == to - from + 1 else { throw LinkError.refused("The song came with a piece missing.") }
                            return (i, data)
                        // Refused here is refused again: asked for another way instead.
                        } catch let e where e is CancellationError || e is Refused || tries >= 2 {
                            throw e
                        } catch {
                            tries += 1
                            try await Task.sleep(nanoseconds: UInt64(tries) * 400_000_000)
                        }
                    }
                }
            }
            for _ in 0 ..< 4 { more() }
            while let (i, data) = try await group.next() {
                got[i] = data
                more()
            }
            return got.reduce(into: Data(capacity: size)) { $0.append($1 ?? Data()) }
        }
    }

    private struct Refused: LocalizedError {
        var errorDescription: String? { "YouTube refused (HTTP 403). Try again in a moment." }
    }

    // MARK: Asking

    private static let version = "1.20261006.10.00"
    /// Search's filter for songs, as the site sends it.
    private static let songsOnly = "EgWKAQIIAWoQEAMQBBAJEAoQBRAREBAQFQ%3D%3D"

    /// As the account when there's one, else signed out.
    private func ask(_ endpoint: String, _ body: [String: String]) async throws -> JSON {
        if let data = try await signedIn(endpoint, body) { return try JSON(data: data) }
        return try await plain(endpoint, body)
    }

    private func plain(_ endpoint: String, _ body: [String: String]) async throws -> JSON {
        let visitor = try await visitorID()
        var all: [String: Any] = body
        all["context"] = ["client": ["clientName": "WEB_REMIX", "clientVersion": Self.version, "hl": "en", "gl": "US", "visitorData": visitor]]
        return try JSON(data: try await post("https://music.youtube.com/youtubei/v1/\(endpoint)?prettyPrint=false", all, [
            "Origin": "https://music.youtube.com", "X-Goog-Visitor-Id": visitor, "Cookie": "SOCS=CAI",
        ]))
    }

    private func visitorID(fresh: Bool = false) async throws -> String {
        if !fresh, let id = await visitor.id { return id }
        let v = try JSON(data: try await post("https://music.youtube.com/youtubei/v1/visitor_id?prettyPrint=false",
                                              ["context": ["client": ["clientName": "WEB_REMIX", "clientVersion": Self.version, "hl": "en", "gl": "US"]]],
                                              ["Origin": "https://music.youtube.com", "Cookie": "SOCS=CAI"]))
        guard let id = v["responseContext"]["visitorData"].string else { throw LinkError.refused("YouTube Music gave an answer this app doesn't know.") }
        if await visitor.id == nil { await visitor.keep(id) }
        return id
    }

    private func post(_ url: String, _ body: [String: Any], _ headers: [String: String]) async throws -> Data {
        var request = URLRequest(url: URL(string: url)!, timeoutInterval: 20)
        request.httpMethod = "POST"
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        request.httpShouldHandleCookies = false
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        return try await load(request)
    }

    private func load(_ request: URLRequest) async throws -> Data {
        do {
            let (data, response) = try await session.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if status == 403 { throw Refused() }
            guard (200 ..< 300).contains(status) else { throw LinkError.refused("YouTube refused (HTTP \(status)). Try again in a moment.") }
            return data
        } catch let e as URLError {
            if e.code == .cancelled { throw CancellationError() }
            throw LinkError.offline
        }
    }
}
