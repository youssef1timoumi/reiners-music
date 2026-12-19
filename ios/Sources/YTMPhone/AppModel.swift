import CryptoKit
import LinkCore
import MediaPlayer
import SwiftUI

enum Output { case phone, computer }

/// The queue, where it plays, and the link with the computer.
@MainActor
final class AppModel: ObservableObject {
    @Published private(set) var link: PairLink?
    /// A code just scanned, waiting for a yes.
    @Published var offered: PairLink?
    @Published private(set) var pc: PCState?
    @Published private(set) var connected = false
    @Published private(set) var output: Output = .phone
    @Published private(set) var queue: [Song] = [] { didSet { saveQueue() } }
    @Published private(set) var index: Int? { didSet { saveQueue() } }
    @Published private(set) var loading = false
    /// Where the music is on its way to, while it moves.
    @Published private(set) var moving: Output?
    @Published var error: String?
    /// Songs a playlist is being picked for.
    @Published var adding: Adding?
    /// Goes up with each change made to playlists here: what shows them loads again.
    @Published var listsChanged = 0
    @Published var shuffle = false
    @Published var repeatOne = false

    let player = Player()
    let store = SongStore()

    private(set) var computer: PCClient?
    /// A server of the owner's (`reiners-music --serve`): with the computer out of reach,
    /// search, lists, downloads and lyrics come from it.
    @Published private(set) var serverLink: PairLink?
    private(set) var server: PCClient?
    /// Whether the server answered last time it was asked.
    @Published private(set) var serverUp = false
    /// When `pc` came, to move its position along between answers.
    private var heardAt = Date()
    /// Which song was asked for last: an earlier one that comes late isn't played.
    private var ask = 0
    private var artwork: (id: String, art: MPMediaItemArtwork)?
    /// The computer's handoff count last seen: when it goes up, the music comes here.
    private var handoff: Int?
    /// Whether the computer's been heard since the app opened: what it plays is shown then.
    private var heardOnce = false
    /// The computer's last ask done: each is done once.
    private var asked: Int?
    /// Asks in a row the computer didn't answer: a blip isn't taken for gone.
    private var misses = 0
    private let name = UIDevice.current.name

    init() {
        // The queue as it was when the app closed: it plays again from there with Play.
        if let data = try? Data(contentsOf: Self.queueFile), let saved = try? JSONDecoder().decode(SavedQueue.self, from: data) {
            queue = saved.songs
            index = saved.index.flatMap { saved.songs.indices.contains($0) ? $0 : nil }
        }
        link = Keychain.load()
        computer = link.map { PCClient(link: $0, name: name) }
        serverLink = Keychain.load(.server)
        server = serverLink.map { PCClient(link: $0, name: name) }
        player.onFinished = { [weak self] in self?.finished() }
        player.onChange = { [weak self] in self?.showOnLockScreen() }
        takeCommands()
        if let data = UserDefaults.standard.data(forKey: "account"), let saved = try? JSONDecoder().decode(AccountInfo.self, from: data), server != nil {
            account = saved
            startAccount()
        }
    }

    // MARK: Link

    func opened(_ url: URL) {
        if let link = PairLink(url.absoluteString) {
            offered = link
        } else {
            error = "That code isn't from Reiner's Music on your network."
        }
    }

    /// Linked to a computer or a server: there's somewhere to get songs from.
    var linked: Bool { link != nil || serverLink != nil }
    /// Songs can be had now: from the computer, or else the server.
    var online: Bool { connected || serverUp }
    /// Where songs, lists and lyrics come from: the computer when it's there, else the server.
    var source: PCClient? { connected ? computer : (serverUp ? server : nil) ?? computer ?? server }

    func accept(_ new: PairLink) {
        if new.isServer {
            serverLink = new
            Keychain.save(new, as: .server)
            server = PCClient(link: new, name: name)
            Task { await checkServer() }
            return
        }
        link = new
        Keychain.save(new)
        computer = PCClient(link: new, name: name)
        pc = nil
        handoff = nil
        Task { await refresh() }
    }

    func unlink() {
        link = nil
        computer = nil
        pc = nil
        connected = false
        output = .phone
        handoff = nil
        outputs = nil
        Keychain.save(nil)
    }

    func unlinkServer() {
        serverLink = nil
        server = nil
        serverUp = false
        Keychain.save(nil, as: .server)
        // The account's key was the server's: signed out with it.
        account = nil
        devices = []
        inboxTask?.cancel()
        saveAccount()
    }

    // MARK: Account (signed in with Google to the server)

    struct AccountInfo: Codable {
        var email: String
        var name: String?
        var device: String
        var base: String
    }

    /// The server people sign in to unless they type another.
    static let defaultServer = "reinersbot.space/music"

    @Published private(set) var account: AccountInfo?
    /// The account's other devices, as last heard.
    @Published private(set) var devices: [AccountDevice] = []
    @Published private(set) var signingIn = false
    private var inboxTask: Task<Void, Never>?
    private var accountAskedAt: Date?

    struct PendingSignIn {
        var base: String
        var url: URL
        var scheme: String
        var redirect: String
        var verifier: String
        var state: String
    }

    /// Where to send the browser to sign in with Google for the server at `text`.
    func prepareSignIn(server text: String) async -> PendingSignIn? {
        guard let base = Account.normalize(text) else {
            error = AccountError.badServer.localizedDescription
            return nil
        }
        signingIn = true
        do {
            let config = try await Account.config(base: base)
            guard config.google, let id = config.ios_client_id, !id.isEmpty else { throw AccountError.noGoogle }
            let scheme = Account.redirectScheme(clientID: id)
            let redirect = scheme + ":/oauth2redirect"
            let verifier = Self.randomText(), state = Self.randomText()
            let challenge = Data(SHA256.hash(data: Data(verifier.utf8))).base64URL
            var c = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
            c.queryItems = [
                URLQueryItem(name: "client_id", value: id),
                URLQueryItem(name: "redirect_uri", value: redirect),
                URLQueryItem(name: "response_type", value: "code"),
                URLQueryItem(name: "scope", value: "openid email profile"),
                URLQueryItem(name: "code_challenge", value: challenge),
                URLQueryItem(name: "code_challenge_method", value: "S256"),
                URLQueryItem(name: "state", value: state),
                URLQueryItem(name: "prompt", value: "select_account"),
            ]
            return PendingSignIn(base: base, url: c.url!, scheme: scheme, redirect: redirect, verifier: verifier, state: state)
        } catch {
            signingIn = false
            self.error = error.localizedDescription
            return nil
        }
    }

    /// Google came back (`callback`, nil when cancelled): the server makes this iPhone one
    /// of the account's devices.
    func finishSignIn(_ pending: PendingSignIn, callback: URL?) async {
        defer { signingIn = false }
        guard let callback else { return }
        let items = URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
        guard value("state") == pending.state else { return }
        guard let code = value("code") else {
            if let why = value("error"), why != "access_denied" { error = "Google said: \(why)" }
            return
        }
        do {
            let signed = try await Account.signIn(base: pending.base, code: code, verifier: pending.verifier, redirect: pending.redirect, deviceName: name)
            guard let link = Account.link(base: pending.base, key: signed.key) else { throw AccountError.badServer }
            accept(link)
            account = AccountInfo(email: signed.email, name: signed.name, device: signed.device, base: pending.base)
            saveAccount()
            startAccount()
        } catch {
            self.error = error.localizedDescription
        }
    }

    func signOut() {
        let server = server
        Task { try? await server?.signOut() }
        unlinkServer()
    }

    private func saveAccount() {
        UserDefaults.standard.set(account.flatMap { try? JSONEncoder().encode($0) }, forKey: "account")
    }

    private static func randomText() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return Data(bytes).base64URL
    }

    /// Commands the account's other devices send here, waited for while signed in.
    private func startAccount() {
        inboxTask?.cancel()
        guard account != nil, let server else { return }
        inboxTask = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    let got = try await server.inbox(wait: 20)
                    for delivered in got { self?.obeyDevice(delivered.cmd) }
                } catch is CancellationError {
                    return
                } catch {
                    try? await Task.sleep(for: .seconds(5))
                }
            }
        }
    }

    /// Tells the server what plays here and asks for the other devices, every 5 s at most.
    private func syncAccount() async {
        guard account != nil, let server else { return }
        if let at = accountAskedAt, Date().timeIntervalSince(at) < 5 { return }
        accountAskedAt = Date()
        let here = output == .phone
        let song = here ? current : nil
        try? await server.presence(DeviceNow(id: song?.id, title: song?.title, artist: song?.artist, playing: here && player.playing, position_ms: here ? player.position * 1000 : nil))
        do {
            devices = try await server.devices().devices.filter { !$0.me }
        } catch LinkError.unlinked {
            unlinkServer()
            error = "This iPhone was signed out of your Reiner's Music account."
        } catch {}
    }

    private func obeyDevice(_ c: DeviceCommand) {
        switch c.cmd {
        case "play":
            guard let songs = c.songs, !songs.isEmpty else { return }
            playHere(songs, at: min(max(c.index ?? 0, 0), songs.count - 1), seconds: (c.position_ms ?? 0) / 1000)
        case "pause": if player.playing { player.pause() }
        case "resume": if !player.playing, player.isLoaded { try? player.resume() }
        case "toggle": if output == .phone { toggle() }
        case "next": if output == .phone { next() }
        case "prev": if output == .phone { previous() }
        case "seek": if let s = c.value, output == .phone { seek(s) }
        default: break
        }
    }

    /// Music another device handed over: it goes on here, from where it was.
    private func playHere(_ songs: [Song], at i: Int, seconds: Double) {
        if output == .computer, connected { tell(.pause) }
        ask += 1
        let this = ask
        output = .phone
        queue = songs
        index = i
        loading = true
        Task {
            do {
                let url = try await store.fetch(songs[i], from: source)
                guard this == ask else { return }
                loading = false
                try player.play(url, at: seconds)
            } catch {
                guard this == ask else { return }
                loading = false
                self.error = error.localizedDescription
            }
        }
    }

    /// What plays (here, or on the computer from here) goes on on another device of the account.
    func playOn(_ device: AccountDevice) {
        guard let server else { return }
        let songs = shownQueue
        guard let index = shownIndex, songs.indices.contains(index) else {
            error = "Play something first, then send it to another device."
            return
        }
        let first = max(0, index - 20)
        let sent = Array(songs[first ..< min(songs.count, first + 100)])
        let at = position
        Task {
            do {
                try await server.send(.play(sent, index: index - first, at: at), to: device.id)
                if output == .phone { player.pause() } else { tell(.pause) }
                added = "Playing on \(device.name)"
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    /// When the server was last asked: with the computer there, it's asked now and then,
    /// so what its card says is true.
    private var serverAskedAt: Date?

    /// A server that answers stands in for the computer when that's out of reach.
    private func checkServer() async {
        guard let server else { return }
        serverAskedAt = Date()
        do {
            _ = try await server.state()
            serverUp = true
            if !connected, store.hasLeft { resumeDownloads() }
        } catch is CancellationError {
        } catch {
            serverUp = false
        }
    }

    /// Runs while the app is on screen.
    func follow() async {
        while !Task.isCancelled {
            await refresh()
            await syncAccount()
            // On its own: a long playlist mustn't hold up the rest.
            Task { await checkLists() }
            // Often enough for the computer's "Play on" to be quick to answer.
            try? await Task.sleep(for: .seconds(output == .computer ? 1 : 2))
        }
    }

    /// When the downloaded playlists were last looked over; nil to do it now.
    private var listsCheckedAt: Date?
    private var checkingLists = false

    /// Back on screen: songs may have been added elsewhere meanwhile.
    func cameBack() { listsCheckedAt = nil }

    /// Songs added to a downloaded playlist, here or anywhere else, download by themselves:
    /// looked for when the app opens and every 5 minutes after.
    private func checkLists() async {
        guard online, let from = source, !checkingLists, store.resyncing == nil,
              listsCheckedAt.map({ Date().timeIntervalSince($0) > 300 }) ?? true else { return }
        checkingLists = true
        defer { checkingLists = false }
        listsCheckedAt = Date()
        var new: [Song] = []
        // An album doesn't change. One that can't be had now is looked at next time.
        for list in store.lists where list.card.kind != "album" {
            guard let songs = try? await from.list(list.card).songs else { continue }
            new += store.gained(list.id, now: songs)
        }
        guard !new.isEmpty else { return }
        download(new)
        added = new.count == 1 ? "Downloading \(new[0].title)" : "Downloading \(new.count) new songs"
    }

    private func refresh() async {
        guard let computer else {
            await checkServer()
            return
        }
        // Here only once there's music here, or on its way: else the computer plays as usual.
        let here = moving == .phone || (moving == nil && output == .phone && player.isLoaded)
        await computer.report(here: here, song: here ? current : nil, seconds: player.position, playing: player.playing)
        do {
            let state = try await computer.state()
            pc = state
            heardAt = Date()
            connected = true
            misses = 0
            if server != nil, serverAskedAt.map({ Date().timeIntervalSince($0) > 30 }) ?? true {
                Task { await checkServer() }
            }
            // Downloads left when the app closed, or when the computer went away.
            if store.hasLeft { resumeDownloads() }
            // Opened while the computer plays and nothing plays here: that's what's shown.
            if !heardOnce {
                heardOnce = true
                if output == .phone, !player.isLoaded, state.playing { output = .computer }
            }
            // Sent here from the computer's "Play on".
            if let count = state.handoff {
                if let before = handoff, count > before, !loading { takeFromComputer(play: true) }
                handoff = count
            }
            // The computer's buttons, for the music here.
            let asks = state.asks ?? []
            if let last = asked {
                for ask in asks where ask.n > last { obey(ask) }
            }
            asked = asks.map(\.n).max() ?? asked ?? 0
        } catch is CancellationError {
            return
        } catch let problem {
            let was = connected
            connected = false
            // Out of reach, what's played is played here: downloads still play.
            misses += 1
            if output == .computer, misses >= 3 { output = .phone }
            if was, problem as? LinkError == .unlinked { error = problem.localizedDescription }
            await checkServer()
        }
    }

    // MARK: What plays

    var current: Song? {
        switch output {
        case .phone:
            guard let index, queue.indices.contains(index) else { return nil }
            return queue[index]
        case .computer:
            guard let pc, !pc.title.isEmpty else { return nil }
            return pc.current ?? Song(id: "", title: pc.title, artist: pc.artist, album: pc.album, cover: pc.cover_url)
        }
    }

    var playing: Bool { output == .phone ? player.playing : pc?.playing ?? false }

    var duration: Double {
        switch output {
        case .phone: return player.isLoaded ? player.duration : Double(current?.duration ?? 0)
        case .computer: return pc?.duration ?? 0
        }
    }

    var position: Double {
        guard output == .computer else { return player.position }
        guard let pc else { return 0 }
        let since = pc.playing ? Date().timeIntervalSince(heardAt) : 0
        return min(pc.position_ms / 1000 + since, pc.duration)
    }

    /// The computer's name as it gives it.
    var computerName: String { pc?.computer ?? "Computer" }

    var shownQueue: [Song] { output == .phone ? queue : pc?.queue ?? [] }
    var shownIndex: Int? { output == .phone ? index : pc?.index }

    func play(_ songs: [Song], at i: Int) {
        guard songs.indices.contains(i) else { return }
        if output == .computer, connected {
            // A long list goes as far as it'll be heard.
            let first = max(0, i - 20)
            let some = Array(songs[first ..< min(songs.count, i + 480)])
            tell { try await $0.play(some, index: i - first, at: 0) }
            return
        }
        // Without the computer or the server, only what's on the phone can play.
        if !online {
            let here = songs.enumerated().filter { store.isHere($0.element) }
            guard let at = here.firstIndex(where: { $0.offset >= i }) ?? here.indices.last else {
                error = "This song isn't downloaded. Connect to your computer to play it, or download it first."
                return
            }
            if here[at].offset != i {
                error = "This song isn't downloaded. Playing the next one that is."
            }
            output = .phone
            queue = here.map(\.element)
            start(at)
            return
        }
        output = .phone
        queue = songs
        start(i)
    }

    // MARK: Queue

    /// Whether the queue here can be changed: the computer's is changed on the computer.
    var queueEditable: Bool { output == .phone }

    /// Right after the song playing now, in their order.
    func playNext(_ songs: [Song]) {
        let songs = songs.filter { !$0.id.isEmpty }
        guard !songs.isEmpty else { return }
        guard queueEditable, let index, !queue.isEmpty else { return play(songs, at: 0) }
        queue.insert(contentsOf: songs, at: index + 1)
        added = songs.count == 1 ? "Playing next: \(songs[0].title)" : "Playing next: \(songs.count) songs"
    }

    /// At the end of the queue.
    func addToQueue(_ songs: [Song]) {
        let songs = songs.filter { !$0.id.isEmpty }
        guard !songs.isEmpty else { return }
        guard queueEditable, index != nil, !queue.isEmpty else { return play(songs, at: 0) }
        queue.append(contentsOf: songs)
        added = songs.count == 1 ? "Added to queue: \(songs[0].title)" : "Added \(songs.count) songs to the queue"
    }

    /// Up next, moved by drag: `from` and `to` count from the song after the one playing.
    func moveUpNext(from: IndexSet, to: Int) {
        guard queueEditable, let index else { return }
        var next = Array(queue[(index + 1)...])
        next.move(fromOffsets: from, toOffset: to)
        queue = Array(queue[...index]) + next
    }

    /// Up next, taken out: offsets count from the song after the one playing.
    func removeUpNext(at offsets: IndexSet) {
        guard queueEditable, let index else { return }
        var next = Array(queue[(index + 1)...])
        next.remove(atOffsets: offsets)
        queue = Array(queue[...index]) + next
    }

    /// Everything after the song playing now goes.
    func clearUpNext() {
        guard queueEditable, let index else { return }
        queue = Array(queue[...index])
    }

    /// What was just put in the queue, shown for a moment.
    @Published var added: String?

    private static var queueFile: URL { URL.applicationSupportDirectory.appending(path: "playing.json") }

    private struct SavedQueue: Codable {
        var songs: [Song]
        var index: Int?
    }

    private func saveQueue() {
        // The computer's queue isn't this one: only the phone's is kept.
        let saved = SavedQueue(songs: Array(queue.prefix(2000)), index: index)
        if let data = try? JSONEncoder().encode(saved) { try? data.write(to: Self.queueFile, options: .atomic) }
    }

    func playShuffled(_ songs: [Song]) {
        guard !songs.isEmpty else { return }
        shuffle = true
        play(songs.shuffled(), at: 0)
    }

    func toggle() {
        if output == .computer { return tell(.toggle) }
        if player.playing {
            player.pause()
        } else if player.isLoaded {
            do { try player.resume() } catch { self.error = error.localizedDescription }
        } else if let index, !loading {
            start(index)
        }
    }

    func next() {
        if output == .computer { return tell(.next) }
        if let i = following() { start(i) }
    }

    func previous() {
        if output == .computer { return tell(.prev) }
        guard let index else { return }
        if player.position > 3 || index == 0 { player.seek(0) } else { start(index - 1) }
    }

    func seek(_ seconds: Double) {
        if output == .computer { tell(.seek(seconds)) } else { player.seek(seconds) }
    }

    func jump(_ i: Int) {
        if output == .computer { tell(.jump(i + (pc?.offset ?? 0))) } else { start(i) }
    }

    private func following() -> Int? {
        guard let index else { return nil }
        if shuffle, queue.count > 1 { return queue.indices.filter { $0 != index }.randomElement() }
        return queue.indices.contains(index + 1) ? index + 1 : nil
    }

    private func finished() {
        if repeatOne, let index { return start(index) }
        if let i = following() {
            start(i)
        } else {
            player.stop()
            showOnLockScreen()
        }
    }

    private func start(_ i: Int) {
        guard queue.indices.contains(i) else { return }
        index = i
        ask += 1
        let this = ask
        let song = queue[i]
        let after = shuffle || !queue.indices.contains(i + 1) ? nil : queue[i + 1]
        loading = true
        player.stop()
        showOnLockScreen()
        Task {
            do {
                let url = try await store.fetch(song, from: source)
                guard this == ask else { return }
                loading = false
                try player.play(url)
            } catch {
                guard this == ask else { return }
                loading = false
                self.error = error.localizedDescription
                return
            }
            // The one after, ready: in the background iOS allows no silence to fetch it in.
            if let after { _ = try? await store.fetch(after, from: source) }
        }
    }

    // MARK: Moving the music

    /// Whether the computer is playing something that could come here.
    var computerPlaying: Bool { connected && pc?.playing == true && pc?.current != nil }

    func move(to new: Output) {
        guard moving == nil else { return }
        switch new {
        // Here already, but the computer plays: it's taken from there.
        case .phone where output == .phone && !computerPlaying: return
        case .computer where output == .computer: return
        case .phone: takeFromComputer()
        case .computer: giveToComputer()
        }
    }

    private func obey(_ asked: Ask) {
        guard output == .phone else { return }
        switch asked.cmd {
        case "toggle": toggle()
        case "next": next()
        case "prev": previous()
        case "seek": if let s = asked.value { seek(s) }
        case "give": move(to: .computer)
        // It plays there already: the computer didn't wait for an answer.
        case "release":
            ask += 1
            loading = false
            player.stop()
            output = .computer
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        default: break
        }
    }

    /// Where the computer can play, as it last said.
    @Published private(set) var outputs: Outputs?

    /// Asked while the picker is open: speakers turn up as they answer.
    func loadOutputs() async {
        guard connected, let computer, let new = try? await computer.outputs() else { return }
        outputs = new
    }

    /// The computer plays on `out`; what plays here goes on there.
    func playOnComputer(_ out: Outputs.Output) {
        guard let computer, moving == nil else { return }
        outputs?.current = out.id
        Task {
            do {
                try await computer.send(.output(out.id))
                if output == .phone { giveToComputer() }
            } catch {
                self.error = error.localizedDescription
                await loadOutputs()
            }
        }
    }

    /// The account's devices that aren't the computer linked here, which has a card of its own.
    var otherDevices: [AccountDevice] {
        guard link != nil, connected, let name = pc?.computer else { return devices }
        return devices.filter { $0.kind == "iphone" || $0.name != name }
    }

    /// What the computer plays goes on here, from where it is; `play`, playing even if
    /// it was paused there (a song picked there while the music plays here).
    private func takeFromComputer(play: Bool = false) {
        guard let computer, let state = pc, let song = state.current else {
            if output == .computer { error = "Nothing from your computer's queue is playing to bring here." }
            output = .phone
            return
        }
        ask += 1
        let this = ask
        loading = true
        moving = .phone
        Task {
            defer { if this == ask { moving = nil } }
            do {
                // Fetched before the computer stops, so there's no long silence.
                let url = try await store.fetch(song, from: source)
                let now = try await computer.state()
                try await computer.send(.pause)
                guard this == ask else { return }
                loading = false
                output = .phone
                queue = state.queue
                index = state.index
                try player.play(url, at: now.current?.id == song.id ? now.position_ms / 1000 : 0)
                // As it was before it moved: the computer pauses as soon as it knows the music is coming here.
                if !state.playing, !play { player.pause() }
            } catch {
                guard this == ask else { return }
                loading = false
                self.error = error.localizedDescription
            }
        }
    }

    /// What plays here goes on on the computer.
    private func giveToComputer() {
        guard let computer else {
            error = LinkError.notFound.localizedDescription
            return
        }
        guard let index, player.isLoaded else {
            output = .computer
            return
        }
        let first = max(0, index - 20)
        let songs = Array(queue[first ..< min(queue.count, index + 480)])
        let at = player.position
        let was = player.playing
        player.pause()
        moving = .computer
        Task {
            defer { moving = nil }
            do {
                try await computer.play(songs, index: index - first, at: at)
                player.stop()
                output = .computer
                MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
                try? await Task.sleep(for: .milliseconds(500))
                await refresh()
            } catch {
                if was { try? player.resume() }
                self.error = error.localizedDescription
            }
        }
    }

    private func tell(_ command: Command) {
        tell { try await $0.send(command) }
    }

    private func tell(_ what: @escaping @Sendable (PCClient) async throws -> Void) {
        guard let computer else {
            error = LinkError.notFound.localizedDescription
            return
        }
        Task {
            do {
                try await what(computer)
                // Long enough for the computer to have done it.
                try? await Task.sleep(for: .milliseconds(400))
                await refresh()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    // MARK: Downloads

    /// The whole of a playlist or album, kept as one: songs added to it later come too
    /// when it's opened again.
    func download(list card: ListCard, songs: [Song]) {
        store.keepList(card, songs: songs)
        download(songs)
    }

    private func resumeDownloads() {
        store.resume(from: source) { [weak self] song, problem in
            self?.error = "\(song.title) didn't download: \(problem.localizedDescription)"
        }
    }

    /// Downloads looked over and set right: see `SongStore.resync`.
    func resync() async {
        guard let from = source, online else {
            error = "Resync needs your computer or your server: open Reiner's Music on it, on the same Wi-Fi or Tailscale."
            return
        }
        await store.resync(from: from) { [weak self] song, problem in
            self?.error = "\(song.title) didn't download: \(problem.localizedDescription)"
        }
    }

    func download(_ songs: [Song]) {
        guard let from = source else {
            error = LinkError.notFound.localizedDescription
            return
        }
        store.download(songs, from: from) { [weak self] song, problem in
            self?.error = "\(song.title) didn't download: \(problem.localizedDescription)"
        }
    }

    // MARK: Lock screen

    private func takeCommands() {
        let center = MPRemoteCommandCenter.shared()
        func on(_ command: MPRemoteCommand, _ act: @escaping @MainActor @Sendable () -> Void) {
            command.addTarget { @Sendable _ in
                Task { @MainActor in act() }
                return .success
            }
        }
        on(center.playCommand) { [weak self] in
            if let self, !self.playing { self.toggle() }
        }
        on(center.pauseCommand) { [weak self] in self?.player.pause() }
        on(center.togglePlayPauseCommand) { [weak self] in self?.toggle() }
        on(center.nextTrackCommand) { [weak self] in self?.next() }
        on(center.previousTrackCommand) { [weak self] in self?.previous() }
        center.changePlaybackPositionCommand.addTarget { @Sendable [weak self] event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            let time = event.positionTime
            Task { @MainActor [weak self] in self?.seek(time) }
            return .success
        }
    }

    func showOnLockScreen() {
        guard output == .phone, let song = current else { return }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: song.title,
            MPMediaItemPropertyArtist: song.artist,
            MPMediaItemPropertyPlaybackDuration: duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: player.position,
            MPNowPlayingInfoPropertyPlaybackRate: player.playing ? Double(player.speed) : 0,
        ]
        if let album = song.album { info[MPMediaItemPropertyAlbumTitle] = album }
        if let artwork, artwork.id == song.id {
            info[MPMediaItemPropertyArtwork] = artwork.art
        } else {
            loadArtwork(song)
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    private func loadArtwork(_ song: Song) {
        guard let url = store.cover(song.id) ?? song.cover.flatMap({ URL(string: $0) }) else { return }
        Task {
            guard let (data, _) = try? await URLSession.shared.data(from: url), let image = UIImage(data: data),
                  current?.id == song.id, artwork?.id != song.id else { return }
            artwork = (song.id, Self.art(image))
            showOnLockScreen()
        }
    }

    /// Made off the main actor: iOS asks for the picture on a thread of its own.
    private nonisolated static func art(_ image: UIImage) -> MPMediaItemArtwork {
        MPMediaItemArtwork(boundsSize: image.size) { _ in image }
    }
}

extension Data {
    /// Base64 for a URL: `-` and `_`, no padding.
    var base64URL: String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
}
