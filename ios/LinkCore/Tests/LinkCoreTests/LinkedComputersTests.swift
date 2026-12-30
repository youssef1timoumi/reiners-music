import Foundation
import Testing
@testable import LinkCore

private func code(_ digit: Character, _ hosts: String) -> PairLink {
    PairLink("reinersmusic://pair?host=\(hosts)&port=26541&token=\(String(repeating: digit, count: 64))")!
}

@Test func severalComputersAreKept() throws {
    var all = LinkedComputers()
    #expect(all.current == nil)
    let desk = all.add(code("a", "192.168.1.2,desk.local"))
    let laptop = all.add(code("b", "192.168.1.3,laptop.local"))
    #expect(desk.new && laptop.new && all.all.count == 2)
    // Adding one doesn't switch by itself.
    #expect(all.current?.id == desk.computer.id)
    all.use(laptop.computer.id)
    all.use(UUID())
    #expect(all.current?.id == laptop.computer.id)
    let kept = try JSONDecoder().decode(LinkedComputers.self, from: JSONEncoder().encode(all))
    #expect(kept == all && kept.current?.id == laptop.computer.id)
}

@Test func aNewCodeForTheSameComputerTakesItsPlace() {
    var all = LinkedComputers()
    let desk = all.add(code("a", "192.168.1.2,desk.local")).computer
    _ = all.add(code("b", "192.168.1.3,laptop.local"))
    // A new code, at another address; then the same code with no name.
    for again in [code("c", "10.0.0.9,DESK.local"), code("c", "10.0.0.7")] {
        let got = all.add(again)
        #expect(!got.new && got.computer.id == desk.id && got.computer.link == again)
    }
    #expect(all.all.count == 2)
    // Two with no name aren't taken for one another, even at the same address.
    var plain = LinkedComputers()
    _ = plain.add(code("a", "192.168.1.2"))
    let second = plain.add(code("b", "192.168.1.2"))
    #expect(second.new)
}

@Test func withOneGoneAnotherIsUsed() {
    var all = LinkedComputers()
    let ids = ["a", "b", "c"].map { all.add(code($0, "\($0).local")).computer.id }
    all.use(ids[1])
    all.remove(ids[0])
    #expect(all.current?.id == ids[1])
    all.remove(ids[1])
    #expect(all.current?.id == ids[2])
    all.remove(ids[2])
    #expect(all.current == nil && all.all.isEmpty)
}

@Test func aComputerIsCalledWhatItSays() {
    var all = LinkedComputers()
    let id = all.add(code("a", "192.168.1.2,desk.local")).computer.id
    #expect(all.current?.shownName == "desk")
    let changed = [(id, "DESK"), (id, "DESK"), (id, ""), (UUID(), "X")].map { all.name($0.0, $0.1) }
    #expect(changed == [true, false, false, false])
    #expect(all.current?.shownName == "DESK")
}
