import Foundation
import Testing
@testable import LinkCore

private let cover = "https://lh3.googleusercontent.com/abc=w544-h544-l90-rj"
private func song(_ id: String, _ title: String = "Song") -> Song { Song(id: id, title: title, artist: "A", album: "B", duration: 200, cover: cover) }
private let slowed = SoundMix(speed: 0.8, reverb: 40)
private let one = song("dQw4w9WgXcQ", "One"), two = song("fRyhqobl0sk", "Two"), three = song("GJkuTz58Ccg", "Three")

@Test func jamCodes() {
    for _ in 0 ..< 50 { let c = Jam.newCode(); #expect(Jam.code(in: c) == c) }
    #expect(Jam.code(in: " abc-234 ") == "ABC234")
    #expect(Jam.code(in: "JMABC234") == "ABC234")
    #expect(Jam.code(in: "JMAB23") == "JMAB23")
    #expect(Jam.code(in: Jam.link("ABC234").absoluteString) == "ABC234")
    for bad in ["", "ABC23O", "ABC2345", "XXABC234", "../../"] { #expect(Jam.code(in: bad) == nil) }
}

/// The same bad ones the desktop app refuses.
@Test func jamSongsAreChecked() throws {
    #expect(JamTrack(one).song == one)
    for id in ["../../../../x", "/tmp/ytmrs-poc", "dQw4w9WgXcQ/", "short", ""] { #expect(JamTrack(song(id)).song == nil) }
    for url in ["file:///a.jpg", "http://i.ytimg.com/vi/x/a.jpg", "https://evil.example/a.jpg", "https://ytimg.com.evil.example/a.jpg",
                "https://evilytimg.com/a.jpg", "https://user@i.ytimg.com/a.jpg", "https://i.ytimg.com:8080/a.jpg", "https://127.0.0.1/a.jpg"] {
        #expect(!Jam.isPicture(url), "\(url)")
        var track = JamTrack(one)
        track.thumbs = [.init(url: url, width: 1, height: 1)]
        #expect(track.song?.cover == nil)
    }
    let good = JamWire.State(queue: [JamTrack(one), JamTrack(two)], index: 9, vid: two.id, pos: 1000, playing: true)
    #expect(JamWire.state(good, ahead: 0)?.index == 1)
    var bad = good
    bad.queue[0].id = "../x"
    #expect(JamWire.state(bad, ahead: 0) == nil)
    #expect(JamWire.read(.init(k: "seek", pos: -5)) == nil)
    #expect(JamWire.read(.init(k: "jump", index: -1)) == nil)
}

@Test func jamPlaces() {
    #expect(Jam.place(in: [one, two, three], after: 0, by: [two.id: "Sam"]) == 2)
    #expect(Jam.place(in: [one], after: 0, by: [:]) == 1)
}

@Test func jamTicks() {
    let at = Date(timeIntervalSince1970: 1000)
    let sent = JamTick(vid: one.id, at: 10, playing: true, when: at)
    func now(_ pos: Double, _ after: Double, playing: Bool = true) -> Bool {
        JamTick(vid: one.id, at: pos, playing: playing, when: at + after).outdates(sent, now: at + after)
    }
    #expect(sent.position(at + 5) == 15)
    #expect(!now(15.2, 5))
    #expect(now(60, 5))
    #expect(now(15, 5, playing: false))
    #expect(now(26, 16))
}

@Test func soundMixes() throws {
    // As the desktop app writes them, with an f32's speed.
    let slowed = try JSONDecoder().decode(SoundMix.self, from: Data(#"{"speed":0.8500000238418579,"keep_pitch":false,"reverb":55,"room":"hall","bass":30}"#.utf8))
    #expect(slowed == SoundMix(speed: 0.85, reverb: 55, room: .hall, bass: 30))
    #expect(slowed.about == "0.85× · Reverb 55% · Bass +30%")
    let odd = try JSONDecoder().decode(SoundMix.self, from: Data(#"{"speed":99,"reverb":1e9,"room":"cave","bass":-4}"#.utf8))
    #expect(odd == SoundMix(speed: 2, reverb: 100))
    let written = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(SoundMix(speed: 0.75, reverb: 65, room: .bigHall))) as? [String: Any])
    #expect(written["room"] as? String == "big_hall" && written["keep_pitch"] as? Bool == false)
    #expect(SoundMix.original.isOriginal && SoundMix(room: .room).sounds(like: .original))
    // The scale from before: 30% of the system's was the "Slowed + reverb" of then.
    #expect((55 ... 63).contains(SoundMix.reverb(wet: 0.3)))
    #expect(abs(slowed.wet - 0.277) < 0.01)
}

/// The song moves on at its own sound's speed, so everyone's place in it does.
@Test func jamSongsKeepTheirSound() {
    let slow = SoundMix(speed: 0.8)
    var state = JamWire.state(JamState(songs: [one, two], index: 1, by: [:], owner: [:], tick: JamTick(vid: two.id, at: 10, playing: true), mixes: [nil, slow]))
    let read = JamWire.state(state, ahead: 0)
    #expect(read?.mixes == [nil, slow] && read?.tick.speed == 0.8)
    #expect(JamTick(vid: two.id, at: 10, playing: true, when: Date(timeIntervalSince1970: 0), speed: 0.8).position(Date(timeIntervalSince1970: 10)) == 18)
    state.mixes = [slow]
    #expect(JamWire.state(state, ahead: 0)?.mixes == [])
}

/// Two iPhones in a room, through the relay at JAM_RELAY (`ws://127.0.0.1:8787`).
@Test(.enabled(if: ProcessInfo.processInfo.environment["JAM_RELAY"] != nil), .timeLimit(.minutes(1)))
func twoInAJam() async throws {
    let relay = URL(string: ProcessInfo.processInfo.environment["JAM_RELAY"]!)!
    let code = Jam.newCode()
    let host = JamConnection(relay: relay, code: code, create: true, name: "Reiner"), guest = JamConnection(relay: relay, code: code, create: false, name: "Sam + 1")
    var fromHost = host.events.makeAsyncIterator(), fromGuest = guest.events.makeAsyncIterator()
    func until<T>(_ it: inout AsyncStream<JamEvent>.AsyncIterator, _ pick: (JamEvent) -> T?) async throws -> T {
        while let e = await it.next() { if let t = pick(e) { return t } }
        throw LinkError.offline
    }
    await host.start()
    let me = try await until(&fromHost) { if case .welcome(let you, let h, _, _, _) = $0 { #expect(you == h); return you } else { return nil } }
    await host.send(JamState(songs: [one, two], index: 0, by: [:], owner: [:], tick: JamTick(vid: one.id, at: 12, playing: true)))
    try await Task.sleep(nanoseconds: 300_000_000)
    // Joining late: where the host is now, not where it was.
    await guest.start()
    let state = try await until(&fromGuest) { if case .state(let s) = $0 { return s } else { return nil } }
    #expect(state.songs == [one, two])
    #expect((12.2 ... 13.5).contains(state.tick.position()))
    let names = try await until(&fromHost) { if case .members(let h, let m) = $0 { #expect(h == me); return m.map(\.name) } else { return nil } }
    #expect(names == ["Reiner", "Sam + 1"])
    await guest.request(.add(three, nil))
    let asked = try await until(&fromHost) { if case .asked(_, let n, let c) = $0 { return (n, c) } else { return nil } }
    #expect(asked.0 == "Sam + 1" && asked.1 == .add(three, nil))
    // Not allowed till the host says so.
    await guest.request(.skip)
    _ = try await until(&fromGuest) { if case .notice = $0 { return true } else { return nil } }
    await host.allow(control: true, adding: true)
    _ = try await until(&fromGuest) { if case .control(true, true) = $0 { return true } else { return nil } }
    for c in [JamCommand.seek(61.5), .toggle, .jump(1), .prev, .next(two, SoundMix(speed: 0.8, reverb: 40)), .mix(SoundMix(speed: 1.2, bass: 10)), .mix(nil)] {
        await guest.request(c)
        let got = try await until(&fromHost) { if case .asked(_, _, let c) = $0 { return c } else { return nil } }
        #expect(got == c)
    }
    await host.send(JamTick(vid: two.id, at: 3, playing: false))
    let at = try await until(&fromGuest) { if case .tick(let t) = $0, t.vid == two.id { return t.position() } else { return nil } }
    #expect(at == 3)
    // The host goes: the other one hosts, and ends it.
    await host.leave()
    _ = try await until(&fromGuest) { if case .members(let h, let m) = $0, m.count == 1 { #expect(h == m[0].id); return true } else { return nil } }
    await guest.leave(end: true)
    let late = JamConnection(relay: relay, code: code, create: false, name: "")
    var fromLate = late.events.makeAsyncIterator()
    try await Task.sleep(nanoseconds: 200_000_000)
    await late.start()
    let why = try await until(&fromLate) { if case .closed(let why) = $0 { return why } else { return nil } }
    #expect(why.contains("no jam"))
}

/// With a real computer hosting JAM_ROOM: it's followed, and a song asked for turns up.
@Test(.enabled(if: ProcessInfo.processInfo.environment["JAM_ROOM"] != nil), .timeLimit(.minutes(1)))
func withAComputer() async throws {
    let env = ProcessInfo.processInfo.environment
    let guest = JamConnection(relay: URL(string: env["JAM_RELAY"]!)!, code: env["JAM_ROOM"]!, create: false, name: "iPhone")
    var events = guest.events.makeAsyncIterator()
    await guest.start()
    var asked = false
    while let e = await events.next() {
        var tick: JamTick?
        if case .state(let s) = e {
            tick = s.tick
            if s.songs.contains(where: { $0.id == three.id }) {
                #expect(s.by[three.id] == "iPhone")
                #expect(s.mixes.count == s.songs.count && s.mixes[s.songs.firstIndex { $0.id == three.id }!] == slowed)
                print("iPhone's sound came with it; the host's own: \(s.mixes[s.index]?.about ?? "as it is")")
                print("iPhone's song is in the computer's queue: \(s.songs.map(\.id))")
                try await Task.sleep(nanoseconds: 1_000_000_000)
                return await guest.leave()
            }
        } else if case .tick(let t) = e { tick = t }
        if let tick, tick.playing, tick.position() > 0.5, !asked {
            asked = true
            print("iPhone hears \(tick.vid) at \(tick.position())")
            await guest.request(.add(three, slowed))
        }
    }
    Issue.record("the jam ended")
}

/// Hosting for a real computer that joins JAM_HOST: it asks for a song, as a guest does.
@Test(.enabled(if: ProcessInfo.processInfo.environment["JAM_HOST"] != nil), .timeLimit(.minutes(1)))
func forAComputer() async throws {
    let env = ProcessInfo.processInfo.environment
    let host = JamConnection(relay: URL(string: env["JAM_RELAY"]!)!, code: env["JAM_HOST"]!, create: true, name: "iPhone")
    var events = host.events.makeAsyncIterator()
    await host.start()
    let began = Date()
    // Slowed, so the computer has to move on at that speed to stay with it.
    func tick() -> JamTick { JamTick(vid: one.id, at: 30 + Date().timeIntervalSince(began) * slowed.speed, playing: true, speed: slowed.speed) }
    while let e = await events.next() {
        if case .welcome = e { await host.send(JamState(songs: [one, two], index: 0, by: [:], owner: [:], tick: tick(), mixes: [slowed, slowed])) }
        if case .members(_, let m) = e, m.count == 2 { print("iPhone hosts \(m.map(\.name))") }
        if case .asked(_, let name, .add(let song, let mix)) = e {
            print("iPhone was asked for \(song.id) by \(name), sounding \(mix?.about ?? "as it is")")
            await host.send(JamState(songs: [one, song, two], index: 0, by: [song.id: name], owner: [:], tick: tick(), mixes: [slowed, mix, slowed]))
            try await Task.sleep(nanoseconds: 8_000_000_000)
            await host.send(tick())
            try await Task.sleep(nanoseconds: 3_000_000_000)
            return await host.leave(end: true)
        }
    }
    Issue.record("the jam ended")
}

@Test func mixesChangeByThemselvesAndPlaylistsDont() {
    func card(_ id: String, _ kind: String = "playlist") -> ListCard { ListCard(kind: kind, id: id, title: "", subtitle: "") }
    #expect(card("RDTMAK5uy_abc").changesByItself && card("VLRDTMAK5uy_abc").changesByItself)
    for id in ["PLRD", "VLPLRD", "LM", "local-RD"] { #expect(!card(id).changesByItself) }
}
