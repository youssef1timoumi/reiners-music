import Foundation
import Testing
@testable import LinkCore

let token = String(repeating: "ab", count: 32)

@Test func aCodeIsRead() {
    let link = PairLink("reinersmusic://pair?host=192.168.1.2%2Cmy-pc.local&port=26541&token=\(token)")
    #expect(link?.hosts == ["192.168.1.2", "my-pc.local"])
    #expect(link?.port == 26541)
}

@Test(arguments: [
    "https://pair?host=192.168.1.2&port=1&token=\(token)",
    "reinersmusic://pair?host=8.8.8.8&port=1&token=\(token)",
    "reinersmusic://pair?host=evil.com&port=1&token=\(token)",
    "reinersmusic://pair?host=evil.com/.local&port=1&token=\(token)",
    "reinersmusic://pair?host=192.168.1.2&port=1&token=abc",
    "reinersmusic://pair?host=192.168.1.2&port=0&token=\(token)",
]) func anythingElseIsnt(_ text: String) {
    #expect(PairLink(text) == nil)
}

/// Against a running reiners-music: set YTM_PAIR to its link.
@Test(.enabled(if: ProcessInfo.processInfo.environment["YTM_PAIR"] != nil))
func theRealServerAnswers() async throws {
    let link = try #require(PairLink(ProcessInfo.processInfo.environment["YTM_PAIR"]!))
    let pc = PCClient(link: link)
    _ = try await pc.state()
    let songs = try await pc.search("daft punk + one more time")
    let first = try #require(songs.first)
    print("search:", songs.count, first)
    let data = try await pc.song(first.id)
    print("song:", data.count, "bytes")
    if let out = ProcessInfo.processInfo.environment["YTM_OUT"] { try data.write(to: URL(fileURLWithPath: out)) }
    try await pc.play(Array(songs.prefix(3)), index: 1, at: 30)
    try await Task.sleep(for: .seconds(8))
    let state = try await pc.state()
    print("state:", state.title, state.playing, state.position_ms, state.index as Any)
    #expect(state.current?.id == songs[1].id)
    try await pc.send(.pause)
    var wrong = link
    wrong.token = String(repeating: "00", count: 32)
    await #expect(throws: LinkError.unlinked) { try await PCClient(link: wrong).state() }
}

@Test func aPlaylistsEntriesGoWithTheirSongs() throws {
    var list = try JSONDecoder().decode(SongList.self, from: Data(#"{"title":"A","songs":[{"id":"a","title":"","artist":""},{"id":"b","title":"","artist":""}],"owned":true,"entries":["s1",null]}"#.utf8))
    #expect(list.entry(0) == "s1")
    #expect(list.entry(1) == nil)
    list.remove(at: 0)
    #expect(list.songs.map(\.id) == ["b"])
    #expect(list.entries?.count == 1)
    // An older computer says neither.
    let old = try JSONDecoder().decode(SongList.self, from: Data(#"{"title":"A","songs":[]}"#.utf8))
    #expect(old.owned == nil)
}

@Test func theComputersOutputsAreRead() throws {
    let all = try JSONDecoder().decode(Outputs.self, from: Data(#"{"outputs":[{"id":"","name":"Default speaker","kind":"default"},{"id":"wasapi:x","name":"Headphones","kind":"card"}],"current":"wasapi:x"}"#.utf8))
    #expect(all.outputs.map(\.name) == ["Default speaker", "Headphones"])
    #expect(all.current == all.outputs[1].id)
    #expect(Command.output("a").json["value"] as? String == "a")
}
