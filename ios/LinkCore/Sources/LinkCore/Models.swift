import Foundation

/// A playlist sent to Discord from the computer or the server, as it says.
public struct DiscordSending: Decodable, Sendable {
    public var sending: Bool
    public var error: String?
}

public struct Song: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var title: String
    public var artist: String
    public var album: String?
    /// Seconds.
    public var duration: Int?
    public var cover: String?

    public init(id: String, title: String, artist: String, album: String? = nil, duration: Int? = nil, cover: String? = nil) {
        self.id = id
        self.title = title
        self.artist = artist
        self.album = album
        self.duration = duration
        self.cover = cover
    }
}

/// What plays on the computer: `State` in the desktop app's `phone.rs`.
public struct PCState: Codable, Equatable, Sendable {
    public var title: String
    public var artist: String
    public var album: String?
    public var cover_url: String?
    public var playing: Bool
    public var liked: Bool
    public var disliked: Bool
    /// off, all or one.
    public var `repeat`: String
    public var shuffle: Bool
    public var volume: Double
    /// Seconds.
    public var duration: Double
    public var position_ms: Double
    public var queue: [Song]
    public var index: Int?
    /// Songs of the computer's queue that come before `queue`'s first.
    public var offset: Int
    /// The computer's name. Older versions of the desktop app don't say.
    public var computer: String?
    /// Goes up each time the computer sends the music to the phone.
    public var handoff: Int?
    /// Asked of the phone, while the music plays there, by the computer's buttons.
    public var asks: [Ask]?

    /// The playing song and those around it, if there is one.
    public var current: Song? { index.flatMap { queue.indices.contains($0) ? queue[$0] : nil } }
}

/// A button pressed on the computer for the phone: `toggle`, `next`, `prev`, `seek` (to
/// `value` seconds), `give` (the music back to the computer) or `release` (the computer took
/// it back by itself: it stops here). Each has its own `n`.
public struct Ask: Codable, Equatable, Sendable {
    public var n: Int
    public var cmd: String
    public var value: Double?
}

/// Where the computer can play: `GET /v1/outputs`.
public struct Outputs: Codable, Equatable, Sendable {
    public struct Output: Codable, Hashable, Identifiable, Sendable {
        /// How the computer knows it; empty for its default.
        public var id: String
        public var name: String
        /// "default", "card", "airplay" or "chromecast".
        public var kind: String
    }

    public var outputs: [Output]
    /// The `id` of the one it plays on.
    public var current: String
}

/// An album or a playlist.
public struct ListCard: Codable, Hashable, Identifiable, Sendable {
    public var kind: String
    public var id: String
    public var title: String
    public var subtitle: String
    public var cover: String?

    public init(kind: String, id: String, title: String, subtitle: String, cover: String? = nil) {
        self.kind = kind
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.cover = cover
    }

    /// One songs can be added to, as far as its id tells (one saved from someone else has the same kind).
    /// One of yours: made in your account, or here and not yet there ("local-").
    public var isOwnPlaylist: Bool { kind == "playlist" && (id.hasPrefix("PL") || id.hasPrefix("local-")) }

    /// One YouTube Music makes and fills with other songs by itself (Replay Mix, Supermix,
    /// its charts): downloaded, it stays as it was, or it would download without end.
    public var changesByItself: Bool {
        kind == "playlist" && (id.hasPrefix("VL") ? id.dropFirst(2) : id[...]).hasPrefix("RD")
    }
}

/// One of Home's rows: albums and playlists ("Mixed for you", "New releases"), or songs.
public struct HomeShelf: Codable, Hashable, Identifiable, Sendable {
    public var title: String
    public var lists: [ListCard]
    public var songs: [Song]
    public var id: String { title }

    public init(title: String, lists: [ListCard], songs: [Song]) {
        self.title = title
        self.lists = lists
        self.songs = songs
    }
}

public struct Home: Codable, Equatable, Sendable {
    public var shelves: [HomeShelf]

    public init(shelves: [HomeShelf]) { self.shelves = shelves }
}

public struct Library: Codable, Equatable, Sendable {
    public var playlists: [ListCard]
    public var albums: [ListCard]

    public init(playlists: [ListCard], albums: [ListCard]) {
        self.playlists = playlists
        self.albums = albums
    }
}

public struct SongList: Codable, Equatable, Sendable {
    public var title: String
    public var songs: [Song]
    /// The account's own playlist, which can be changed. Older versions of the desktop app don't say.
    public var owned: Bool?
    /// Each song's entry in it, to take that one out.
    public var entries: [String?]?

    public init(title: String = "", songs: [Song], owned: Bool? = nil, entries: [String?]? = nil) {
        self.title = title
        self.songs = songs
        self.owned = owned
        self.entries = entries
    }

    public func entry(_ i: Int) -> String? {
        guard let entries, entries.count == songs.count, entries.indices.contains(i) else { return nil }
        return entries[i]
    }

    /// The song at `i` goes, and its entry with it.
    public mutating func remove(at i: Int) {
        if let all = entries, all.count == songs.count { entries?.remove(at: i) } else { entries = nil }
        songs.remove(at: i)
    }
}

public enum Command: Equatable, Sendable {
    case toggle, pause, resume, next, prev, shuffle, cycleRepeat, like
    case volume(Double)
    /// Seconds.
    case seek(Double)
    /// A song of the computer's whole queue.
    case jump(Int)
    /// One of `Outputs`, by its id.
    case output(String)

    var json: [String: Any] {
        switch self {
        case .toggle: return ["cmd": "toggle"]
        case .pause: return ["cmd": "pause"]
        case .resume: return ["cmd": "resume"]
        case .next: return ["cmd": "next"]
        case .prev: return ["cmd": "prev"]
        case .shuffle: return ["cmd": "shuffle"]
        case .cycleRepeat: return ["cmd": "repeat"]
        case .like: return ["cmd": "like"]
        case .volume(let v): return ["cmd": "set_volume", "value": min(max(v, 0), 1)]
        case .seek(let s): return ["cmd": "seek", "value": max(s, 0)]
        case .jump(let i): return ["cmd": "jump", "value": i]
        case .output(let id): return ["cmd": "output", "value": id]
        }
    }
}

/// A playlist or album downloaded on the computer, with its songs.
public struct OfflineList: Codable, Hashable, Identifiable, Sendable {
    public var kind: String
    public var id: String
    public var title: String
    public var subtitle: String
    public var cover: String?
    public var songs: [Song]

    public var card: ListCard { ListCard(kind: kind, id: id, title: title, subtitle: subtitle, cover: cover) }
}

/// A song's lyrics, from the source the computer shows them from.
public struct Lyrics: Codable, Equatable, Sendable {
    public struct Line: Codable, Equatable, Sendable {
        /// Start and length, in milliseconds.
        public var t: Int
        public var d: Int
        public var text: String
        /// A break nobody sings over.
        public var gap: Bool?

        public init(t: Int, d: Int, text: String, gap: Bool? = nil) {
            self.t = t
            self.d = d
            self.text = text
            self.gap = gap
        }
    }

    public var lines: [Line]
    public var synced: Bool?
    public var source: String?

    public init(lines: [Line], synced: Bool? = nil, source: String? = nil) {
        self.lines = lines
        self.synced = synced
        self.source = source
    }

    /// The line sung at `seconds`: the last one started.
    public func line(at seconds: Double) -> Int? {
        guard synced == true else { return nil }
        let ms = Int(seconds * 1000)
        return lines.lastIndex { $0.t <= ms }
    }
}
