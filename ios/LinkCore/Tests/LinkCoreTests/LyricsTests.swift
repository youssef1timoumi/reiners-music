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

final class ServerLinkTests: XCTestCase {
    private let token = String(repeating: "ab", count: 32)

    func testAServerCodeSaysSo() throws {
        let link = try XCTUnwrap(PairLink("reinersmusic://pair?host=100.70.1.2&port=26541&token=\(token)&server=1"))
        XCTAssertTrue(link.isServer)
        XCTAssertEqual(link.hosts, ["100.70.1.2"])
        let computer = try XCTUnwrap(PairLink("reinersmusic://pair?host=192.168.1.2&port=26541&token=\(token)"))
        XCTAssertFalse(computer.isServer)
    }

    func testALinkKeptBeforeServersStillLoads() throws {
        let old = #"{"hosts":["192.168.1.2"],"port":26541,"token":"\#(token)"}"#
        let link = try JSONDecoder().decode(PairLink.self, from: Data(old.utf8))
        XCTAssertFalse(link.isServer)
    }

    func testAServerOutsideThePrivateNetworkIsRefused() {
        XCTAssertNil(PairLink("reinersmusic://pair?host=8.8.8.8&port=26541&token=\(token)&server=1"))
    }
}
