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

    func testAServerOnTheInternetIsHTTPSOnly() throws {
        let link = try XCTUnwrap(PairLink("reinersmusic://pair?url=https%3A%2F%2Freinersbot.space%2Fmusic&token=\(token)&server=1"))
        XCTAssertTrue(link.isServer)
        XCTAssertEqual(link.base, "https://reinersbot.space/music")
        XCTAssertEqual(link.hosts, ["reinersbot.space"])
        for bad in ["http%3A%2F%2Freinersbot.space%2Fmusic", "https%3A%2F%2Fa%40evil.com%2Fmusic", "https%3A%2F%2Freinersbot.space%2Fmusic%3Fx%3D1", "javascript%3Aalert(1)"] {
            XCTAssertNil(PairLink("reinersmusic://pair?url=\(bad)&token=\(token)&server=1"), bad)
        }
        // A computer's link never takes an internet address.
        XCTAssertNil(PairLink("reinersmusic://pair?url=https%3A%2F%2Freinersbot.space%2Fmusic&token=\(token)"))
    }

    func testAServerOutsideThePrivateNetworkIsRefused() {
        XCTAssertNil(PairLink("reinersmusic://pair?host=8.8.8.8&port=26541&token=\(token)&server=1"))
    }
}

final class AccountTests: XCTestCase {
    func testServersAreHTTPSOnly() {
        XCTAssertEqual(Account.normalize(" reinersbot.space/music/ "), "https://reinersbot.space/music")
        XCTAssertNil(Account.normalize("http://reinersbot.space/music"))
        XCTAssertNil(Account.normalize(""))
    }

    func testASignInMakesAServerLink() throws {
        let key = String(repeating: "ab", count: 32)
        let link = try XCTUnwrap(Account.link(base: "https://reinersbot.space/music", key: key))
        XCTAssertTrue(link.isServer)
        XCTAssertEqual(link.base, "https://reinersbot.space/music")
        XCTAssertEqual(link.token, key)
    }

    func testGooglesRedirectIsTheIDTurnedAround() {
        XCTAssertEqual(Account.redirectScheme(clientID: "123-abc.apps.googleusercontent.com"), "com.googleusercontent.apps.123-abc")
    }

    func testCommandsReadAsTheComputerSendsThem() throws {
        let text = #"[{"from":"ab12","cmd":{"cmd":"play","songs":[{"id":"abcdefghijk","title":"T","artist":"A"}],"index":0,"position_ms":3000}},{"from":"ab12","cmd":{"cmd":"pause"}}]"#
        let got = try JSONDecoder().decode([Delivered].self, from: Data(text.utf8))
        XCTAssertEqual(got.map(\.cmd.cmd), ["play", "pause"])
        XCTAssertEqual(got[0].cmd.songs?.first?.id, "abcdefghijk")
    }
}
