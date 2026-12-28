import Foundation
import Testing
@testable import LinkCore

/// The first that can answers; what the first one said is the problem told.
@Test func theNextOneStandsIn() async throws {
    struct Fake: MusicSource {
        var problem: LinkError?
        var name = ""
        func give<T>(_ v: T) throws -> T { if let problem { throw problem }; return v }
        func home() async throws -> Home { try give(Home(shelves: [])) }
        func library() async throws -> Library { try give(Library(playlists: [], albums: [])) }
        func offline() async throws -> [OfflineList] { try give([]) }
        func search(_ text: String) async throws -> [Song] { try give([Song(id: name, title: "", artist: "")]) }
        func list(_ card: ListCard) async throws -> SongList { try give(SongList(songs: [])) }
        func lyrics(_ song: Song) async throws -> Lyrics { try give(Lyrics(lines: name == "none" ? [] : [.init(t: 0, d: 0, text: name)])) }
        func song(_ id: String) async throws -> Data { try give(Data()) }
        func reachable() async throws { try give(()) }
    }
    let song = Song(id: "", title: "", artist: "")
    let two = FirstOf([Fake(problem: .refused("a")), Fake(name: "b")])
    #expect(try await two.search("").first?.id == "b")
    #expect(try await FirstOf([Fake(name: "a"), Fake(name: "none")]).lyrics(song).lines.first?.text == "a")
    await #expect(throws: LinkError.refused("a")) { try await FirstOf([Fake(problem: .refused("a")), Fake(problem: .notFound)]).song("") }
}

@Test func aRowIsASong() throws {
    let json = #"{"playlistItemData":{"videoId":"fRyhqobl0sk"},"flexColumns":[{"musicResponsiveListItemFlexColumnRenderer":{"text":{"runs":[{"text":"Song"}]}}},{"musicResponsiveListItemFlexColumnRenderer":{"text":{"runs":[{"text":"A"},{"text":" & "},{"text":"B"},{"text":" • "},{"text":"3:22"}]}}}]}"#
    let song = YouTubeReader.row(try JSON(data: Data(json.utf8)))
    #expect(song == Song(id: "fRyhqobl0sk", title: "Song", artist: "A & B", duration: 202))
    // An id that could be a path is no song.
    #expect(YouTubeReader.row(try JSON(data: Data(json.replacingOccurrences(of: "fRyhqobl0sk", with: "../../../ab").utf8))) == nil)
}

@Test func lyricsAreMatchedByLength() throws {
    let hits = #"[{"duration":300,"syncedLyrics":"[00:01.00]other"},{"duration":201,"plainLyrics":"plain"},{"duration":203.5,"syncedLyrics":"[00:01.50]one\n[00:04.00]\n[00:06.00]two"}]"#
    let words = try LRCLib.pick(Data(hits.utf8), seconds: 202)
    #expect(words.synced == true)
    #expect(words.lines == [.init(t: 1500, d: 2500, text: "one"), .init(t: 4000, d: 2000, text: "", gap: true), .init(t: 6000, d: 197500, text: "two")])
    #expect(try LRCLib.pick(Data(hits.utf8), seconds: 100).lines.isEmpty)
}

@Test func titlesAreCleanedForLyrics() {
    #expect(LRCLib.names(Song(id: "", title: "Joji - Run (Official Video)", artist: "Joji")) == ("Run", "Joji"))
    #expect(LRCLib.names(Song(id: "", title: "METWAHECH (feat. Someone)", artist: "EMP1RE, X")) == ("METWAHECH", "EMP1RE"))
    #expect(LRCLib.names(Song(id: "", title: "Song (Remix)", artist: "A")) == ("Song (Remix)", "A"))
}

@Test func aVideosNamesAreTriedBothWays() {
    let tries = LRCLib.tries(Song(id: "", title: "A - Song (Official Visualiser)", artist: "Some Channel"))
    #expect(tries.map(\.title) == ["A - Song", "Song"] && tries.map(\.artist) == ["Some Channel", "A"])
    #expect(LRCLib.tries(Song(id: "", title: "Song", artist: "A")).count == 1)
}

@Test func youTubesOwnLyrics() throws {
    let next = #"{"contents":{"singleColumnMusicWatchNextResultsRenderer":{"tabbedRenderer":{"watchNextTabbedResultsRenderer":{"tabs":[{"tabRenderer":{"title":"Up next"}},{"tabRenderer":{"endpoint":{"browseEndpoint":{"browseId":"MPLYt_x"}}}}]}}}}}"#
    #expect(YouTubeReader.lyricsPage(try JSON(data: Data(next.utf8))) == "MPLYt_x")
    let page = #"{"contents":{"sectionListRenderer":{"contents":[{"musicDescriptionShelfRenderer":{"description":{"runs":[{"text":"one\r\n\r\ntwo"}]},"footer":{"runs":[{"text":"Source: LyricFind"}]}}}]}}}"#
    let words = YouTubeReader.lyrics(try JSON(data: Data(page.utf8)))
    #expect(words?.lines.map(\.text) == ["one", "two"] && words?.synced == false && words?.source == "LyricFind")
    #expect(YouTubeReader.lyrics(try JSON(data: Data(#"{"contents":{"messageRenderer":{"text":{"runs":[{"text":"Lyrics not available"}]}}}}"#.utf8))) == nil)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["YOUTUBE_LIVE"] != nil)) func lyricsForReal() async throws {
    let youtube = Live.shared
    #expect(try await youtube.ownLyrics("cX8NKrUYad8")?.lines.isEmpty == false)
    #expect(try await youtube.ownLyrics("nPtHkvq6IOg") == nil)
    for song in [Song(id: "ZjrZWIISlY8", title: "Souk", artist: "Samara"), Song(id: "Ymhx_ygBeAU", title: "Noss Ellil", artist: "A.L.A", duration: 197),
                 Song(id: "cX8NKrUYad8", title: "Ya Lili", artist: "Balti & Hamouda"), Song(id: "4NRXx6U8ABQ", title: "Blinding Lights", artist: "The Weeknd", duration: 200)] {
        let words = try await youtube.lyrics(song)
        print("LIVE \(song.title): \(words.lines.count) lines, \(words.source ?? "-"), follows the song: \(words.synced == true)")
        #expect(!words.lines.isEmpty)
    }
    #expect(try await youtube.lyrics(Song(id: "nPtHkvq6IOg", title: "freestyle EMP1RE", artist: "tuniso-canadien")).lines.isEmpty)
}

@Test func shelfTitlesHaveNoEmoji() {
    #expect(YouTubeReader.plain("New & Now \u{1F525}") == "New & Now")
    #expect(YouTubeReader.plain("Top 100 \u{2764}\u{FE0F} 2026") == "Top 100 2026")
    #expect(YouTubeReader.plain("أغاني") == "أغاني")
}

@Test func brokenFilesAreLeftAlone() {
    for bytes in [Data(), Data("not a song".utf8), Data([0, 0, 0, 255] + Array("moov".utf8))] { #expect(PlainM4A.make(bytes) == nil) }
}

/// Asks YouTube for real: set YOUTUBE_LIVE=1. SONG_OUT keeps the song it gets.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["YOUTUBE_LIVE"] != nil))
struct Live {
    // Kept: on Linux a session let go of while its last request ends crashes.
    static let shared = YouTube()
    var youtube: YouTube { Self.shared }

    @Test func song() async throws {
        for id in ["fRyhqobl0sk", "dQw4w9WgXcQ"] {
            let began = Date()
            let data = try await youtube.song(id)
            print("song \(id): \(data.count) bytes in \(Date().timeIntervalSince(began)) s")
            #expect(data.range(of: Data("moof".utf8)) == nil)
            #expect(data.count > 2_000_000)
            if let to = ProcessInfo.processInfo.environment["SONG_OUT"] { try data.write(to: URL(fileURLWithPath: to + "/\(id).m4a")) }
        }
    }

    /// Every song a search finds comes whole, four at a time as the downloads do.
    @Test func manySongs() async throws {
        let songs = Array(try await youtube.search(ProcessInfo.processInfo.environment["FIND"] ?? "joji").prefix(12))
        let began = Date()
        try await withThrowingTaskGroup(of: Void.self) { group in
            var next = songs.makeIterator()
            func more() {
                guard let song = next.next() else { return }
                group.addTask {
                    let began = Date()
                    let data = try await youtube.song(song.id)
                    print("got \(song.id): \(data.count) bytes in \(String(format: "%.1f", Date().timeIntervalSince(began))) s")
                    // 128 kbit/s, more or less.
                    #expect(Double(data.count) / Double(song.duration ?? 1) > 14000)
                }
            }
            for _ in 0 ..< 4 { more() }
            while try await group.next() != nil { more() }
        }
        print("got all \(songs.count) in \(String(format: "%.1f", Date().timeIntervalSince(began))) s")
    }

    @Test func pages() async throws {
        let found = try await youtube.search("joji slow dancing in the dark")
        let top = try #require(found.first)
        print("search: \(found.count), first \(top)")
        #expect(found.allSatisfy { !$0.artist.isEmpty && $0.duration != nil && $0.cover != nil })
        let words = try await youtube.lyrics(top)
        print("lyrics: \(words.lines.count) lines, synced \(words.synced == true)")
        #expect(words.lines.count > 5)
        let home = try await youtube.home()
        for s in home.shelves { print("home: \(s.title): \(s.lists.count) lists, \(s.songs.count) songs") }
        let lists = home.shelves.flatMap(\.lists)
        for kind in ["playlist", "album"] {
            guard let card = lists.first(where: { $0.kind == kind }) else { continue }
            let list = try await youtube.list(card)
            print("\(kind): \(list.title): \(list.songs.count) songs, first \(String(describing: list.songs.first))")
            #expect(!list.songs.isEmpty && !list.title.isEmpty)
        }
        let album = try await youtube.list(ListCard(kind: "album", id: ProcessInfo.processInfo.environment["ALBUM"] ?? "MPREb_4pL8gzRtw1p", title: "", subtitle: ""))
        print("album: \(album.title): \(album.songs.count), first \(String(describing: album.songs.first))")
        #expect(album.songs.allSatisfy { !$0.artist.isEmpty && $0.album != nil && $0.cover != nil })
        let long = try await youtube.list(ListCard(kind: "playlist", id: "PL4fGSI1pDJn6puJdseH2Rt9sMvt9E2M4i", title: "", subtitle: ""))
        print("chart: \(long.title): \(long.songs.count)")
    }
}
