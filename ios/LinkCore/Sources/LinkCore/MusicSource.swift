import Foundation

/// Somewhere music comes from: the computer, the server, or YouTube asked by this iPhone.
public protocol MusicSource: Sendable {
    func home() async throws -> Home
    func library() async throws -> Library
    func offline() async throws -> [OfflineList]
    func search(_ text: String) async throws -> [Song]
    func list(_ card: ListCard) async throws -> SongList
    func lyrics(_ song: Song) async throws -> Lyrics
    /// The song as a plain .m4a.
    func song(_ id: String) async throws -> Data
    /// Whether it answers.
    func reachable() async throws
}

extension PCClient: MusicSource {}

/// Songs from the first of these that has them, in order; lyrics from the last ones first,
/// which look in more places.
public struct FirstOf: MusicSource {
    public let sources: [any MusicSource]
    public init(_ sources: [any MusicSource]) { self.sources = sources }

    private func first<T: Sendable>(_ all: [any MusicSource], _ work: (any MusicSource) async throws -> T) async throws -> T {
        var why: Error = LinkError.offline
        for (i, source) in all.enumerated() {
            do {
                return try await work(source)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                try Task.checkCancellation()
                // What the first one said is what matters: the rest only stand in for it.
                if i == 0 { why = error }
            }
        }
        throw why
    }

    /// What the first of them that can do `work` gives.
    public func any<T: Sendable>(_ work: @Sendable (any MusicSource) async throws -> T) async throws -> T { try await first(sources, work) }

    public func home() async throws -> Home { try await first(sources) { try await $0.home() } }
    public func library() async throws -> Library { try await first(sources) { try await $0.library() } }
    public func offline() async throws -> [OfflineList] { try await first(sources) { try await $0.offline() } }
    public func search(_ text: String) async throws -> [Song] { try await first(sources) { try await $0.search(text) } }
    public func list(_ card: ListCard) async throws -> SongList { try await first(sources) { try await $0.list(card) } }
    public func song(_ id: String) async throws -> Data { try await first(sources) { try await $0.song(id) } }
    public func reachable() async throws { try await first(sources) { try await $0.reachable() } }
    public func lyrics(_ song: Song) async throws -> Lyrics {
        try await first(sources.reversed()) {
            let words = try await $0.lyrics(song)
            if words.lines.isEmpty { throw LinkError.refused("No lyrics.") }
            return words
        }
    }
}
