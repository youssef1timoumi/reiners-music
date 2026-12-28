import Foundation

/// A JSON value that can be walked without checking each step.
struct JSON {
    let raw: Any?
    init(_ raw: Any?) { self.raw = raw }
    init(data: Data) throws { raw = try JSONSerialization.jsonObject(with: data) }

    subscript(_ key: String) -> JSON { JSON((raw as? [String: Any])?[key]) }
    subscript(_ i: Int) -> JSON {
        let all = raw as? [Any] ?? []
        return JSON(all.indices.contains(i) ? all[i] : nil)
    }
    var list: [JSON] { (raw as? [Any] ?? []).map { JSON($0) } }
    var string: String? { raw as? String }
    var number: Double? { (raw as? NSNumber)?.doubleValue }
    var exists: Bool { raw != nil && !(raw is NSNull) }
    var runs: [JSON] { self["runs"].list }
    /// A text's runs, joined.
    var text: String? {
        let s = runs.compactMap { $0["text"].string }.joined()
        return s.isEmpty ? nil : s
    }
    /// The first string under `key`, however deep.
    func find(_ key: String) -> String? {
        if let map = raw as? [String: Any] {
            if let s = map[key] as? String { return s }
            for v in map.values { if let s = JSON(v).find(key) { return s } }
        } else if let all = raw as? [Any] {
            for v in all { if let s = JSON(v).find(key) { return s } }
        }
        return nil
    }
}

/// Reads the answers music.youtube.com itself gets. The same as the desktop app's `ytm.rs`,
/// for the pages the phone shows: update them together.
enum YouTubeReader {
    struct HomePart { var shelves: [HomeShelf]; var more: String? }
    struct Songs { var songs: [Song]; var entries: [String?]; var more: String? }

    static func home(_ v: JSON) -> HomePart {
        let first = v["contents"]["singleColumnBrowseResultsRenderer"]["tabs"][0]["tabRenderer"]["content"]["sectionListRenderer"]
        let sec = first.exists ? first : v["continuationContents"]["sectionListContinuation"]
        return HomePart(shelves: sec["contents"].list.compactMap(shelf), more: next(sec))
    }

    private static func shelf(_ s: JSON) -> HomeShelf? {
        let r = s["musicCarouselShelfRenderer"]
        guard let title = r["header"]["musicCarouselShelfBasicHeaderRenderer"]["title"].text.map(plain) else { return nil }
        let items = r["contents"].list.filter { !isVideo($0) }
        let lists = items.compactMap { card($0["musicTwoRowItemRenderer"]) }
        let songs = items.compactMap { row($0["musicResponsiveListItemRenderer"]) ?? songCard($0["musicTwoRowItemRenderer"]) }
        return lists.isEmpty && songs.isEmpty ? nil : HomeShelf(title: title, lists: lists, songs: songs)
    }

    /// A title without the emoji YouTube Music puts in some.
    static func plain(_ title: String) -> String {
        var kept = String.UnicodeScalarView()
        kept.append(contentsOf: title.unicodeScalars.filter { !($0.properties.isEmoji && $0.value > 0x238C) && $0.value != 0xFE0F && $0.value != 0x200D })
        return String(kept).split(separator: " ").joined(separator: " ")
    }

    /// The page of a song's lyrics, in what `next` answers.
    static func lyricsPage(_ v: JSON) -> String? {
        v["contents"]["singleColumnMusicWatchNextResultsRenderer"]["tabbedRenderer"]["watchNextTabbedResultsRenderer"]["tabs"].list
            .compactMap { $0["tabRenderer"]["endpoint"]["browseEndpoint"]["browseId"].string }
            .first { $0.hasPrefix("MPLY") }
    }

    /// The words on that page, not timed; nil when it says there are none.
    static func lyrics(_ v: JSON) -> Lyrics? {
        let shelf = v["contents"]["sectionListRenderer"]["contents"].list.map { $0["musicDescriptionShelfRenderer"] }.first(where: \.exists)
        guard let shelf, let words = shelf["description"].text else { return nil }
        let lines = words.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let source = shelf["footer"].text.map { $0.replacingOccurrences(of: "Source: ", with: "") }
        return lines.isEmpty ? nil : Lyrics(lines: lines.map { Lyrics.Line(t: 0, d: 0, text: $0) }, synced: false, source: source ?? "YouTube Music")
    }

    static func search(_ v: JSON) -> [Song] {
        v["contents"]["tabbedSearchResultsRenderer"]["tabs"][0]["tabRenderer"]["content"]["sectionListRenderer"]["contents"].list
            .flatMap { $0["musicShelfRenderer"]["contents"].list }
            .compactMap { row($0["musicResponsiveListItemRenderer"]) }
    }

    static func accountName(_ v: JSON) -> String? {
        v["actions"][0]["openPopupAction"]["popup"]["multiPageMenuRenderer"]["header"]["activeAccountHeaderRenderer"]["accountName"].text
    }

    // MARK: Playlists and albums

    private static func header(_ two: JSON) -> JSON {
        let top = two["tabs"][0]["tabRenderer"]["content"]["sectionListRenderer"]["contents"][0]
        // One of your own has its header inside another.
        let own = top["musicEditablePlaylistDetailHeaderRenderer"]["header"]["musicResponsiveHeaderRenderer"]
        return own.exists ? own : top["musicResponsiveHeaderRenderer"]
    }

    static func title(_ v: JSON) -> String { header(v["contents"]["twoColumnBrowseResultsRenderer"])["title"].text ?? "" }

    /// How many songs a mix says it has: it goes on without end otherwise.
    static func count(_ v: JSON) -> Int? {
        let parts = header(v["contents"]["twoColumnBrowseResultsRenderer"])["secondSubtitle"].runs.compactMap { $0["text"].string }
        guard let part = parts.first(where: { $0.contains("song") || $0.contains("track") }) else { return nil }
        return Int(part.prefix { $0.isNumber || $0 == "," }.filter(\.isNumber))
    }

    /// A playlist's page, or a further one of it.
    static func playlist(_ v: JSON) -> Songs {
        let first = v["contents"]["twoColumnBrowseResultsRenderer"]["secondaryContents"]["sectionListRenderer"]["contents"][0]
        let added = v["onResponseReceivedActions"][0]["appendContinuationItemsAction"]["continuationItems"]
        let cont = v["continuationContents"]
        let shelf = [first["musicPlaylistShelfRenderer"], first["musicShelfRenderer"], cont["musicPlaylistShelfContinuation"], cont["musicShelfContinuation"]]
            .first { $0.exists } ?? JSON(nil)
        let items = added.exists ? added.list : shelf["contents"].list
        var out = Songs(songs: [], entries: [], more: token(items) ?? next(shelf))
        for i in items {
            let r = i["musicResponsiveListItemRenderer"]
            guard let song = row(r) else { continue }
            out.songs.append(song)
            out.entries.append(r["playlistItemData"]["playlistSetVideoId"].string)
        }
        return out
    }

    static func album(_ v: JSON) -> SongList? {
        let two = v["contents"]["twoColumnBrowseResultsRenderer"]
        let h = header(two)
        guard let title = h["title"].text else { return nil }
        let artist = h["straplineTextOne"].text ?? ""
        let picture = cover(h["thumbnail"])
        let songs = two["secondaryContents"]["sectionListRenderer"]["contents"].list
            .flatMap { $0["musicShelfRenderer"]["contents"].list }
            .compactMap { row($0["musicResponsiveListItemRenderer"]) }
            .map { song in
                // A row leaves out what the header already says.
                var song = song
                if song.artist.isEmpty { song.artist = artist }
                if song.album == nil { song.album = title }
                if song.cover == nil { song.cover = picture }
                return song
            }
        return SongList(title: title, songs: songs, owned: false)
    }

    /// The library's grid of playlists or albums, or a further part of it.
    static func grid(_ v: JSON) -> (cards: [ListCard], more: String?) {
        let added = v["onResponseReceivedActions"][0]["appendContinuationItemsAction"]["continuationItems"]
        if added.exists { return (added.list.compactMap { card($0["musicTwoRowItemRenderer"]) }, token(added.list)) }
        let part = v["continuationContents"]["gridContinuation"]
        let sections = v["continuationContents"]["sectionListContinuation"]["contents"].list
        let grids = part.exists ? [part] : sections.map { $0["gridRenderer"] }.filter(\.exists)
        let items = grids.flatMap { $0["items"].list }
        return (items.compactMap { card($0["musicTwoRowItemRenderer"]) }, grids.compactMap { next($0) }.first ?? token(items))
    }

    // MARK: Pieces

    private static func next(_ sec: JSON) -> String? { sec["continuations"][0]["nextContinuationData"]["continuation"].string }

    private static func token(_ items: [JSON]) -> String? {
        items.lazy.compactMap { $0["continuationItemRenderer"]["continuationEndpoint"]["continuationCommand"]["token"].string }.first
    }

    private static func pageType(_ nav: JSON) -> String? {
        nav["browseEndpoint"]["browseEndpointContextSupportedConfigs"]["browseEndpointContextMusicConfig"]["pageType"].string
    }

    /// A video rather than a song: Home leaves them out, as the computer does.
    private static func isVideo(_ item: JSON) -> Bool {
        let two = item["musicTwoRowItemRenderer"], r = item["musicResponsiveListItemRenderer"]
        for part in [two["navigationEndpoint"], r["overlay"], r["flexColumns"][0]] {
            if let type = part.find("musicVideoType") {
                return ["MUSIC_VIDEO_TYPE_OMV", "MUSIC_VIDEO_TYPE_UGC", "MUSIC_VIDEO_TYPE_OFFICIAL_SOURCE_MUSIC"].contains(type)
            }
        }
        return false
    }

    /// An album or playlist shown as a card.
    static func card(_ r: JSON) -> ListCard? {
        guard let title = r["title"].text else { return nil }
        let nav = r["navigationEndpoint"]
        var kind = "playlist", id: String
        if let list = nav["watchPlaylistEndpoint"]["playlistId"].string {
            id = list
        } else if let page = nav["browseEndpoint"]["browseId"].string {
            switch pageType(nav) {
            case "MUSIC_PAGE_TYPE_ALBUM", "MUSIC_PAGE_TYPE_AUDIOBOOK": (kind, id) = ("album", page)
            case "MUSIC_PAGE_TYPE_PLAYLIST": id = page.hasPrefix("VL") ? String(page.dropFirst(2)) : page
            default: return nil
            }
        } else {
            return nil
        }
        return ListCard(kind: kind, id: id, title: title, subtitle: r["subtitle"].text ?? "", cover: cover(r["thumbnailRenderer"]))
    }

    private static func songCard(_ r: JSON) -> Song? {
        guard let title = r["title"].text, let id = r["navigationEndpoint"]["watchEndpoint"]["videoId"].string, YouTube.isVideoID(id) else { return nil }
        return Song(id: id, title: title, artist: artists(r["subtitle"].runs), cover: cover(r["thumbnailRenderer"]))
    }

    private static func isArtist(_ run: JSON) -> Bool {
        ["MUSIC_PAGE_TYPE_ARTIST", "MUSIC_PAGE_TYPE_USER_CHANNEL"].contains(pageType(run["navigationEndpoint"]) ?? "")
    }

    /// The names in "Song • A & B • 3:22": the linked ones, or else the first part that's a name.
    private static func artists(_ runs: [JSON]) -> String {
        let linked = runs.filter(isArtist).compactMap { $0["text"].string }
        if !linked.isEmpty { return linked.joined(separator: ", ") }
        let line = runs.compactMap { $0["text"].string }.joined()
        let parts = line.components(separatedBy: " • ").filter { !["Song", "Video", "Episode", ""].contains($0) }
        return parts.first { duration($0) == nil && !$0.hasSuffix(" plays") && !$0.hasSuffix(" views") } ?? ""
    }

    /// A song in a list: search, playlists, albums, Quick picks.
    static func row(_ r: JSON) -> Song? {
        let columns = r["flexColumns"].list.map { $0["musicResponsiveListItemFlexColumnRenderer"]["text"] }
        guard let first = columns.first, let title = first.text,
              let id = r["playlistItemData"]["videoId"].string ?? first.runs.lazy.compactMap({ $0["navigationEndpoint"]["watchEndpoint"]["videoId"].string }).first,
              YouTube.isVideoID(id) else { return nil }
        let rest = columns.dropFirst().flatMap(\.runs)
        let album = rest.first { pageType($0["navigationEndpoint"]) == "MUSIC_PAGE_TYPE_ALBUM" }?["text"].string
        let fixed = r["fixedColumns"][0]["musicResponsiveListItemFixedColumnRenderer"]["text"].text
        let length = fixed.flatMap(duration) ?? rest.lazy.compactMap { $0["text"].string.flatMap(duration) }.first
        return Song(id: id, title: title, artist: artists(columns.count > 1 ? columns[1].runs : []), album: album, duration: length, cover: cover(r["thumbnail"]))
    }

    /// "3:45" in seconds.
    static func duration(_ s: String) -> Int? {
        let parts = s.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count > 1, parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.isASCIIDigit) }) else { return nil }
        return parts.reduce(0) { $0 * 60 + (Int($1) ?? 0) }
    }

    /// The picture, big enough for the player.
    private static func cover(_ r: JSON) -> String? {
        let inner = r["musicThumbnailRenderer"].exists ? r["musicThumbnailRenderer"] : r["croppedSquareThumbnailRenderer"]
        guard let url = inner["thumbnail"]["thumbnails"].list.last?["url"].string else { return nil }
        return sized(url, 544)
    }

    static func sized(_ url: String, _ px: Int) -> String {
        guard url.contains("googleusercontent.com") || url.contains("ggpht.com"), let i = url.lastIndex(of: "=") else { return url }
        let options = url[url.index(after: i)...].split(separator: "-")
        let crop = options.contains("p") || options.contains("c")
        return "\(url[..<i])=w\(px)-h\(px)\(crop ? "-p" : "")-l90-rj"
    }
}

private extension Character {
    var isASCIIDigit: Bool { isASCII && isNumber }
}
