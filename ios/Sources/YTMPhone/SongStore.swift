import AVFoundation
import Foundation
import LinkCore

/// A playlist or album downloaded here: it stays one in Downloads, and plays offline.
struct SavedList: Codable, Identifiable, Hashable {
    var card: ListCard
    var songs: [Song]
    var id: String { card.id }
}

/// Songs on the phone: downloaded ones, kept until deleted, and ones only played,
/// which make room for newer ones. Also the library's lists as last seen, for offline.
@MainActor
final class SongStore: ObservableObject {
    /// Newest first.
    @Published private(set) var downloaded: [Song] = []
    /// Being fetched now.
    @Published private(set) var downloading: Set<String> = []
    /// Waiting their turn, in order. Kept on disk with those being fetched, so closing the
    /// app loses none: they carry on once the computer is reached again.
    @Published private(set) var waiting: [Song] = []
    /// Those being fetched now.
    private var active: [String: Song] = [:]
    /// Stopped for the computer being out of reach: the rest wait for it.
    private var held = false
    /// The downloads at work, each taking songs from `waiting` in turn.
    private var workers: [UUID: Task<Void, Never>] = [:]
    /// Which worker has which song, so stopping a song stops its worker.
    private var workerOf: [String: UUID] = [:]
    /// What the downloads were last started with: to start workers again after a stop.
    private var lastSource: PCClient?
    private var lastFailed: ((Song, Error) -> Void)?
    /// Bytes the downloads take.
    @Published private(set) var used: Int64 = 0
    /// Playlists and albums downloaded, newest first.
    @Published private(set) var lists: [SavedList] = []

    private let kept: URL
    private let cache: URL
    private let listCache: URL
    private var loads: [String: Task<URL, Error>] = [:]
    private static let cacheLimit = 1_000_000_000
    /// Songs fetched at once: the computer fetches each from the web first, which is slow alone.
    private static let atOnce = 3

    init() {
        let files = FileManager.default
        kept = URL.applicationSupportDirectory.appending(path: "Songs", directoryHint: .isDirectory)
        cache = URL.cachesDirectory.appending(path: "Songs", directoryHint: .isDirectory)
        listCache = URL.applicationSupportDirectory.appending(path: "Lists", directoryHint: .isDirectory)
        for folder in [kept, cache, listCache] {
            try? files.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        // The computer can give them again: not worth iCloud's room.
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        for var folder in [kept, listCache] {
            try? folder.setResourceValues(values)
        }
        if let data = try? Data(contentsOf: index), let songs = try? JSONDecoder().decode([Song].self, from: data) {
            downloaded = songs.filter { files.fileExists(atPath: file($0.id, in: kept).path) }
        }
        if let data = try? Data(contentsOf: listsIndex), let saved = try? JSONDecoder().decode([SavedList].self, from: data) {
            lists = saved
        }
        if let data = try? Data(contentsOf: queueFile), let songs = try? JSONDecoder().decode([Song].self, from: data) {
            let have = Set(downloaded.map(\.id))
            waiting = songs.filter { !have.contains($0.id) }
        }
        measure()
    }

    private var index: URL { kept.appending(path: "index.json") }
    private var listsIndex: URL { kept.appending(path: "playlists.json") }
    private var queueFile: URL { kept.appending(path: "queue.json") }

    private func saveQueue() {
        let all = Array(active.values) + waiting
        if let data = try? JSONEncoder().encode(all) { try? data.write(to: queueFile, options: .atomic) }
    }

    // MARK: Playlists kept

    func savedList(_ id: String) -> SavedList? { lists.first { $0.id == id } }

    /// How many of its songs are on the phone, of how many.
    func progress(_ list: SavedList) -> (here: Int, of: Int) {
        (list.songs.filter(isDownloaded).count, list.songs.count)
    }

    /// Kept as a playlist, with its songs as they are now: first, as the newest.
    func keepList(_ card: ListCard, songs: [Song]) {
        lists.removeAll { $0.id == card.id }
        lists.insert(SavedList(card: card, songs: songs), at: 0)
        saveLists()
    }

    /// No longer kept; its songs go too, but for those another kept list has.
    func removeList(_ id: String) {
        guard let list = savedList(id) else { return }
        lists.removeAll { $0.id == id }
        let others = Set(lists.flatMap { $0.songs.map(\.id) })
        for song in list.songs where !others.contains(song.id) { delete(song) }
        saveLists()
    }

    /// No longer kept as a playlist; its songs stay in Downloads.
    func forgetList(_ id: String) {
        lists.removeAll { $0.id == id }
        saveLists()
    }

    func renameList(_ id: String, to title: String) {
        guard let i = lists.firstIndex(where: { $0.id == id }) else { return }
        lists[i].card.title = title
        saveLists()
    }

    private func saveLists() {
        if let data = try? JSONEncoder().encode(lists) { try? data.write(to: listsIndex, options: .atomic) }
    }

    private func file(_ id: String, in folder: URL) -> URL { folder.appending(path: "\(id).m4a") }

    func isDownloaded(_ song: Song) -> Bool { downloaded.contains { $0.id == song.id } }

    // MARK: Resync

    /// How far a resync is: songs looked at, of how many. Nil when none runs.
    @Published private(set) var resyncing: (done: Int, of: Int)?
    /// What the last resync did, in a line.
    @Published private(set) var resynced: String?

    /// Every download looked over: a song whose file is missing or won't open is fetched
    /// again, as are songs a downloaded playlist has gained or lacks; lyrics and covers
    /// missing are fetched. Songs to fetch go through the download queue.
    func resync(from pc: PCClient, failed: @escaping (Song, Error) -> Void) async {
        guard resyncing == nil else { return }
        resynced = nil
        var broken: [Song] = []
        for song in downloaded where !plays(file(song.id, in: kept)) {
            try? FileManager.default.removeItem(at: file(song.id, in: kept))
            downloaded.removeAll { $0.id == song.id }
            broken.append(song)
        }
        if !broken.isEmpty { save(); measure() }
        if let library: Library = remembered("library") { await adopt(library.playlists + library.albums, from: pc) }

        // Playlists as they are now on the computer: new songs come too.
        var gained: [Song] = []
        for list in lists {
            let songs = (try? await pc.list(list.card).songs) ?? list.songs
            if songs != list.songs, !songs.isEmpty { replaceSongs(of: list.id, with: songs) }
            gained += songs.filter { !isDownloaded($0) }
        }
        let refetch = broken + gained.filter { song in !broken.contains { $0.id == song.id } }
        download(refetch, from: pc, failed: failed)

        // Lyrics and covers for the rest, a few at a time.
        let here = downloaded
        resyncing = (0, here.count)
        var lyricsFound = 0
        let jobs = here.map { song in
            let cover = kept.appending(path: "\(song.id).jpg")
            return (song, lyricsKept(song.id) == nil, cover, !FileManager.default.fileExists(atPath: cover.path))
        }
        await withTaskGroup(of: Bool.self) { group in
            var next = jobs.makeIterator()
            func more() {
                guard let (song, needsLyrics, cover, needsCover) = next.next() else { return }
                group.addTask { @Sendable in
                    var found = false
                    if needsCover, let text = song.cover, let url = URL(string: text),
                       let (data, _) = try? await URLSession.shared.data(from: url) {
                        try? data.write(to: cover, options: .atomic)
                    }
                    if needsLyrics, let words = try? await pc.lyrics(song), !words.lines.isEmpty {
                        await MainActor.run { self.keepLyrics(words, for: song.id) }
                        found = true
                    }
                    return found
                }
            }
            for _ in 0 ..< 4 { more() }
            while let found = await group.next() {
                if found { lyricsFound += 1 }
                if let now = resyncing { resyncing = (now.done + 1, now.of) }
                more()
            }
        }
        resyncing = nil
        var said: [String] = []
        if !broken.isEmpty { said.append("\(broken.count) broken song\(broken.count == 1 ? "" : "s") downloading again") }
        let added = refetch.count - broken.count
        if added > 0 { said.append("\(added) new song\(added == 1 ? "" : "s") from your playlists") }
        if lyricsFound > 0 { said.append("lyrics for \(lyricsFound) song\(lyricsFound == 1 ? "" : "s")") }
        resynced = said.isEmpty ? "Everything is in sync." : said.joined(separator: " · ").capitalizedFirst
    }

    /// Whether a downloaded file is there and opens as audio with some length.
    private func plays(_ url: URL) -> Bool {
        guard let audio = try? AVAudioFile(forReading: url) else { return false }
        return audio.length > 0
    }

    /// Playlists and albums whose every song is already here, though downloaded before
    /// playlists were kept as such (or song by song), become downloaded playlists. Their
    /// songs are as last seen, else asked of the computer, when there's one.
    func adopt(_ cards: [ListCard], from pc: PCClient?) async {
        var known = Set(lists.map(\.id))
        for card in cards where !known.contains(card.id) {
            var songs: [Song]? = remembered("\(card.kind)-\(card.id)")
            if songs == nil, let pc {
                songs = try? await pc.list(card).songs
                if let songs { remember(songs, as: "\(card.kind)-\(card.id)") }
            }
            guard let songs, !songs.isEmpty, songs.allSatisfy(isDownloaded) else { continue }
            lists.append(SavedList(card: card, songs: songs))
            known.insert(card.id)
            saveLists()
        }
    }

    /// The computer's downloaded lists, whose songs come with them.
    func adopt(_ offline: [OfflineList]) {
        for list in offline where savedList(list.id) == nil && !list.songs.isEmpty && list.songs.allSatisfy(isDownloaded) {
            lists.append(SavedList(card: list.card, songs: list.songs))
        }
        saveLists()
    }

    /// A kept playlist's songs as they are now: those it gained since it was last seen.
    /// Others missing here were stopped or deleted, so they aren't fetched by themselves.
    func gained(_ id: String, now songs: [Song]) -> [Song] {
        guard let list = savedList(id), !songs.isEmpty, songs != list.songs else { return [] }
        let had = Set(list.songs.map(\.id))
        replaceSongs(of: id, with: songs)
        return songs.filter { !had.contains($0.id) && !isDownloaded($0) && !isWaiting($0) }
    }

    private func replaceSongs(of id: String, with songs: [Song]) {
        guard let i = lists.firstIndex(where: { $0.id == id }) else { return }
        lists[i].songs = songs
        saveLists()
    }

    func isWaiting(_ song: Song) -> Bool { downloading.contains(song.id) || waiting.contains { $0.id == song.id } }

    /// Whether it plays without the computer.
    func isHere(_ song: Song) -> Bool { local(song.id) != nil }

    func local(_ id: String) -> URL? {
        guard !id.isEmpty else { return nil }
        return [kept, cache].map { file(id, in: $0) }.first { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// The downloaded song's cover, for offline.
    func cover(_ id: String) -> URL? {
        let url = kept.appending(path: "\(id).jpg")
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// The song's file, from the computer unless it's here. Asked for twice, it's fetched once.
    func fetch(_ song: Song, from pc: PCClient?) async throws -> URL {
        if let url = local(song.id) { return url }
        if let load = loads[song.id] { return try await load.value }
        guard let pc else { throw LinkError.notFound }
        let to = file(song.id, in: cache)
        let load = Task<URL, Error> {
            let data = try await pc.song(song.id)
            try data.write(to: to, options: .atomic)
            return to
        }
        loads[song.id] = load
        defer { loads[song.id] = nil }
        // Stopped downloads stop their request too.
        let url = try await withTaskCancellationHandler { try await load.value } onCancel: { load.cancel() }
        prune(keeping: song.id)
        return url
    }

    /// Kept on the phone, a few at a time. The first problem stops the rest, as they'd
    /// fail the same way; it's given to `failed`.
    func download(_ songs: [Song], from pc: PCClient?, failed: @escaping (Song, Error) -> Void) {
        let new = songs.filter { !$0.id.isEmpty && !isDownloaded($0) && !isWaiting($0) }
        var seen = Set<String>()
        waiting += new.filter { seen.insert($0.id).inserted }
        saveQueue()
        held = false
        lastSource = pc
        lastFailed = failed
        startWorkers()
    }

    private func startWorkers() {
        guard let failed = lastFailed else { return }
        let pc = lastSource
        for _ in 0 ..< max(0, Self.atOnce - workers.count) where !waiting.isEmpty {
            let id = UUID()
            workers[id] = Task { [weak self] in
                await self?.work(pc, failed, as: id)
                self?.workers[id] = nil
            }
        }
    }

    /// Carries on with those left, as when the app opened, or after the computer was away.
    func resume(from pc: PCClient?, failed: @escaping (Song, Error) -> Void) {
        guard !waiting.isEmpty, workers.isEmpty else { return }
        download([], from: pc, failed: failed)
    }

    var hasLeft: Bool { !waiting.isEmpty }

    private func work(_ pc: PCClient?, _ failed: @escaping (Song, Error) -> Void, as worker: UUID) async {
        while !held, !Task.isCancelled, !waiting.isEmpty {
            let song = waiting.removeFirst()
            downloading.insert(song.id)
            active[song.id] = song
            workerOf[song.id] = worker
            do {
                try await keep(song, from: pc)
            } catch where Task.isCancelled {
                // Stopped: nothing to tell.
            } catch let problem as LinkError where problem == .unlinked {
                waiting.insert(song, at: 0)
                held = true
            } catch let problem as LinkError where problem == .notFound {
                // Out of reach, or only this song too slow? If the computer answers, it's the
                // song: it fails alone and the rest go on, rather than it being tried for ever.
                if let pc, (try? await pc.state()) != nil {
                    failed(song, problem)
                } else {
                    waiting.insert(song, at: 0)
                    held = true
                }
            } catch {
                // This one only: the rest go on.
                failed(song, error)
            }
            downloading.remove(song.id)
            active[song.id] = nil
            workerOf[song.id] = nil
            saveQueue()
        }
    }

    /// Stops every download, those under way too.
    func cancelWaiting() {
        waiting.removeAll()
        for worker in workers.values { worker.cancel() }
        saveQueue()
    }

    /// Stops these songs' downloads, under way or waiting; the others go on.
    func stop(_ songs: [Song]) {
        let ids = Set(songs.map(\.id))
        waiting.removeAll { ids.contains($0.id) }
        for id in ids {
            if let worker = workerOf[id] {
                workers[worker]?.cancel()
                workers[worker] = nil
            }
        }
        saveQueue()
        // The stopped workers' share of what's left goes to new ones.
        startWorkers()
    }

    private func keep(_ song: Song, from pc: PCClient?) async throws {
        let from = try await fetch(song, from: pc)
        let to = file(song.id, in: kept)
        // Copied: the player may be reading the one it was played from.
        if from != to, !FileManager.default.fileExists(atPath: to.path) {
            try FileManager.default.copyItem(at: from, to: to)
        }
        if let text = song.cover, let url = URL(string: text), let (data, _) = try? await URLSession.shared.data(from: url) {
            try? data.write(to: kept.appending(path: "\(song.id).jpg"), options: .atomic)
        }
        // Its lyrics too, so they show offline: none is no reason to fail the song.
        if lyricsKept(song.id) == nil, let pc, let words = try? await pc.lyrics(song) {
            keepLyrics(words, for: song.id)
        }
        if !isDownloaded(song) { downloaded.insert(song, at: 0) }
        save()
        measure()
    }

    // MARK: Lyrics

    private func lyricsFile(_ id: String) -> URL { kept.appending(path: "\(id).lyrics.json") }

    /// Lyrics fetched before: kept with a download, or from the last time it was played.
    func lyricsKept(_ id: String) -> Lyrics? {
        guard let data = try? Data(contentsOf: lyricsFile(id)) else { return nil }
        return try? JSONDecoder().decode(Lyrics.self, from: data)
    }

    func keepLyrics(_ words: Lyrics, for id: String) {
        if let data = try? JSONEncoder().encode(words) { try? data.write(to: lyricsFile(id), options: .atomic) }
    }

    func delete(_ song: Song) {
        downloaded.removeAll { $0.id == song.id }
        try? FileManager.default.removeItem(at: file(song.id, in: kept))
        try? FileManager.default.removeItem(at: kept.appending(path: "\(song.id).jpg"))
        try? FileManager.default.removeItem(at: lyricsFile(song.id))
        save()
        measure()
    }

    func deleteAll() {
        for song in downloaded { delete(song) }
        lists.removeAll()
        saveLists()
    }

    private func save() {
        if let data = try? JSONEncoder().encode(downloaded) { try? data.write(to: index, options: .atomic) }
    }

    private func measure() {
        let files = (try? FileManager.default.contentsOfDirectory(at: kept, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        used = files.reduce(0) { $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
    }

    /// The oldest songs only played go once there's too much of them.
    private func prune(keeping id: String) {
        let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey]
        let files = (try? FileManager.default.contentsOfDirectory(at: cache, includingPropertiesForKeys: Array(keys))) ?? []
        var all: [(url: URL, size: Int, date: Date)] = files.compactMap { url in
            guard let v = try? url.resourceValues(forKeys: keys) else { return nil }
            return (url, v.fileSize ?? 0, v.contentModificationDate ?? .distantPast)
        }
        all.sort { $0.date < $1.date }
        var total = all.reduce(0) { $0 + $1.size }
        for old in all where total > Self.cacheLimit && old.url.lastPathComponent != "\(id).m4a" {
            try? FileManager.default.removeItem(at: old.url)
            total -= old.size
        }
    }

    // MARK: Lists, for offline

    /// What the computer last gave under `key`.
    func remembered<T: Decodable>(_ key: String) -> T? {
        guard let data = try? Data(contentsOf: listFile(key)) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    func remember(_ value: some Encodable, as key: String) {
        if let data = try? JSONEncoder().encode(value) { try? data.write(to: listFile(key), options: .atomic) }
    }

    private func listFile(_ key: String) -> URL {
        let safe = key.map { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" ? $0 : "_" }
        return listCache.appending(path: String(safe) + ".json")
    }
}

private extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}
