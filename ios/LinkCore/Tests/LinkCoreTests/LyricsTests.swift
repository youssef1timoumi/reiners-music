import XCTest
@testable import LinkCore

final class LyricsTests: XCTestCase {
    func testTheLineSungIsTheLastStarted() throws {
        let json = #"{"lines":[{"t":1000,"d":2000,"text":"one","gap":false},{"t":3000,"d":2000,"text":"two","gap":false}],"synced":true,"source":"LRCLib"}"#
        let lyrics = try JSONDecoder().decode(Lyrics.self, from: Data(json.utf8))
        XCTAssertNil(lyrics.line(at: 0.5))
        XCTAssertEqual(lyrics.line(at: 1), 0)
        XCTAssertEqual(lyrics.line(at: 3.2), 1)
        XCTAssertEqual(lyrics.line(at: 99), 1)
    }

    func testPlainLyricsFollowNothing() {
        let lyrics = Lyrics(lines: [.init(t: 0, d: 0, text: "words")], synced: false)
        XCTAssertNil(lyrics.line(at: 10))
    }
}
