import CryptoKit
import LinkCore
import MediaPlayer
import Network
import SwiftUI

enum Output { case phone, computer }

/// The queue, where it plays, and the link with the computer.
@MainActor
final class AppModel: ObservableObject {
    /// The computers linked, and which of them is used.
    @Published private(set) var computers = Keychain.computers() {
        didSet { if computers != oldValue { Keychain.save(computers, as: .computers) } }
    }
    /// The code of the one that's used.
    var link: PairLink? { computers.current?.link }
    /// How the other computers were when last looked at (`lookAtOthers`).
    @Published private(set) var others: [UUID: OtherComputer] = [:]
    /// The computer the music is moving to, when that's another than the one in use.
    @Published private(set) var movingTo: LinkedComputer?
    private var clients: [UUID: PCClient] = [:]
    /// A code just scanned, waiting for a yes.
    @Published var offered: PairLink?
    /// Told to the screen when it changes; not for its position alone, which goes on with
    /// each answer and is read as time passes.
    private(set) var pc: PCState? {
        willSet {
            var new = newValue
            if let pc { new?.position_ms = pc.position_ms }
            if new != pc { objectWillChange.send() }
        }
    }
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
    /// The name and picture shown for you, chosen on this iPhone (Profile.swift).
    @Published var profileName = UserDefaults.standard.string(forKey: "profile name") ?? "" {
        didSet { UserDefaults.standard.set(profileName, forKey: "profile name") }
    }
    @Published var profilePhoto: Data? = AppModel.savedPhoto() { didSet { AppModel.savePhoto(profilePhoto) } }
    /// Playlist changes made with the computer off, done there once it's back (PlaylistViews.swift).
    @Published var pendingEdits: [PendingEdit] = PendingEdit.saved() { didSet { PendingEdit.save(pendingEdits) } }
    var sendingEdits = false
    @Published var tab = Tab.home
    @Published var shuffle = false
    /// How many sheets are up, for the one on top to say what went wrong (`problems`).
    @Published var sheets = 0
    @Published var repeatOne = false

    let player = Player()
    let store = SongStore()
    /// Listening together (JamModel.swift).
    private(set) lazy var jam = JamModel(self)
    /// The volume of music that plays somewhere else (Volume.swift).
    private(set) lazy var far = FarVolume(self)
    /// Your YouTube Music sign-in on this iPhone, and YouTube Music asked with it: Home,
    /// Search and downloads need no computer and no server.
    let youtube: YouTubeAccount
    let phone: YouTube
    /// Whether this iPhone has a connection at all.
    @Published private(set) var net = true
    private let watcher = NWPathMonitor()
    /// A song that has to be downloaded before it plays: how is being asked.
    @Published var asking: PlayAsk?
    /// The song being got to play right after.
    @Published private(set) var getting: Song?
    /// Whether the computer and the server have been looked for since the app opened.
    private var lookedOnce = false

    private(set) var computer: PCClient?
    /// A server of the owner's (`reiners-music --serve`): with the computer out of reach,
    /// search, lists, downloads and lyrics come from it.
    @Published private(set) var serverLink: PairLink?
    /// Nil with the server switched off here (`useServer`), though this iPhone is linked with it.
    private(set) var server: PCClient?
    /// The server at rest: nothing is asked of it or told to it, and the link stays.
    @Published var useServer = UserDefaults.standard.object(forKey: "use server") as? Bool ?? true {
        didSet {
            guard useServer != oldValue else { return }
            UserDefaults.standard.set(useServer, forKey: "use server")
            switchServer()
        }
    }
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
        let youtube = YouTubeAccount()
        self.youtube = youtube
        phone = YouTube { endpoint, body in try await youtube.answer(endpoint, body) }
        // The queue as it was when the app closed: it plays again from there with Play.
        if let saved: SavedQueue = Disk.shared.read(Self.queueFile) {
            queue = saved.songs
            index = saved.index.flatMap { saved.songs.indices.contains($0) ? $0 : nil }
        }
        computer = computers.current.map(client)
        serverLink = Keychain.load(.server)
        server = useServer ? serverLink.map { PCClient(link: $0, name: name) } : nil
        player.onFinished = { [weak self] in self?.finished() }
        player.onChange = { [weak self] in self?.showOnLockScreen() }
        player.onHeld = { [weak self] held in
            guard let self, self.jam.guest else { return }
            self.pausedHere = held
            if !held { self.jam.follow() }
        }
        takeCommands()
        if let data = UserDefaults.standard.data(forKey: "account"), let saved = try? JSONDecoder().decode(AccountInfo.self, from: data), serverLink != nil {
            account = saved
            startAccount()
        }
        watcher.pathUpdateHandler = { [weak self] path in
            let up = path.status == .satisfied
            Task { @MainActor [weak self] in
                guard let self, self.net != up else { return }
                self.net = up
                self.resumedAt = nil
                if up { self.youtube.netCameBack() }
            }
        }
        watcher.start(queue: .main)
    }

    // MARK: Link

    func opened(_ url: URL) {
        if url.scheme == "reinersmusic", url.host == "jam", let code = Jam.code(in: url.lastPathComponent) {
            // A web page can open such a link: asked before joining.
            if code != jam.code { jam.invited = code }
        } else if let link = PairLink(url.absoluteString) {
            offered = link
        } else {
            error = "That code isn't from Reiner's Music on your network."
        }
    }

    /// Whether a song plays straight away without being here: from the computer, or the server.
    var online: Bool { connected || serverUp }
    /// Whether any song can be started: in a jam, one that isn't here is got for one time.
    private var playsAny: Bool { online || (jam.active && net) }
    /// Where those come from.
    private var direct: FirstOf? {
        let from: [any MusicSource] = [connected ? computer : nil, serverUp ? server : nil].compactMap { $0 }
        return from.isEmpty ? nil : FirstOf(from)
    }
    /// Where downloads come from: this iPhone gets them itself, which is quickest, and the
    /// computer or the server stands in for a song it can't get.
    private var getter: FirstOf { FirstOf([phone] + (direct?.sources ?? [])) }
    /// Where pages come from with the computer away: YouTube Music itself, or the server
    /// first when nobody's signed in here.
    private var pages: FirstOf {
        guard serverUp, let server else { return FirstOf([phone]) }
        return FirstOf(youtube.signedIn ? [phone, server] : [server, phone])
    }

    /// Home, search, lists and lyrics. The computer's answer (signed in as you) is the one
    /// wanted, but one that's gone quiet doesn't hold things up: the others are asked too if
    /// it hasn't answered in a moment, and the first answer wins.
    func fetch<T: Sendable>(_ work: @escaping @Sendable (any MusicSource) async throws -> T) async throws -> T {
        let pages = pages
        guard connected, Date().timeIntervalSince(heardAt) < 10, let computer else { return try await pages.any(work) }
        return try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask { try await work(computer) }
            group.addTask {
                try await Task.sleep(for: .milliseconds(1500))
                return try await pages.any(work)
            }
            var first: Error?
            while let answer = await group.nextResult() {
                switch answer {
                case .success(let value):
                    group.cancelAll()
                    return value
                case .failure(let problem):
                    if Task.isCancelled { throw CancellationError() }
                    first = first ?? problem
                }
            }
            throw first ?? LinkError.notFound
        }
    }

    /// Plays Discord's playlists for this iPhone (see `DiscordModel`).
    let discord = DiscordModel()

    func accept(_ new: PairLink) {
        if new.isServer {
            serverLink = new
            Keychain.save(new, as: .server)
            if useServer { switchServer() } else { useServer = true }
            return
        }
        let had = computers.current?.id
        let got = computers.add(new)
        clients[got.computer.id] = nil
        others[got.computer.id] = nil
        if had == nil || had == got.computer.id {
            letGo()
            useCurrent()
        } else {
            use(got.computer)
        }
        if got.new, computers.all.count > 1 { added = "Added \(got.computer.shownName)" }
        Task { await refresh() }
    }

    // MARK: Computers

    /// A linked computer that isn't the one in use.
    enum OtherComputer: Equatable {
        /// What it plays, if it does.
        case open(playing: String?)
        case away
        /// It has a new code: this one is no good any more.
        case unlinked
    }

    private func client(_ c: LinkedComputer) -> PCClient {
        if let client = clients[c.id] { return client }
        let client = PCClient(link: c.link, name: name)
        clients[c.id] = client
        return client
    }

    /// From now on `c` is the computer: its library, its songs and its buttons. The music
    /// stays where it is. `state`, when it was just asked.
    func use(_ c: LinkedComputer, state: PCState? = nil) {
        guard let old = computers.current, old.id != c.id, computers[c.id] != nil else { return }
        letGo()
        keepLists(of: old.id)
        computers.use(c.id)
        takeLists(of: c.id)
        others[c.id] = nil
        useCurrent(state)
    }

    /// The computer that was used stops offering its buttons for what plays here.
    private func letGo() {
        guard let old = computer else { return }
        Task {
            await old.report(here: false, song: nil, seconds: 0, playing: false)
            _ = try? await old.state()
        }
    }

    /// The link starts over, with whichever computer is the one in use now.
    private func useCurrent(_ state: PCState? = nil) {
        computer = computers.current.map(client)
        // Nil first: where the last one was in its song isn't carried over (`pc`).
        pc = nil
        pc = state
        heardAt = Date()
        connected = state != nil
        handoff = state?.handoff
        asked = nil
        misses = 0
        outputs = nil
        listsChanged += 1
    }

    func unlink(_ c: LinkedComputer) {
        clients[c.id] = nil
        others[c.id] = nil
        guard c.id == computers.current?.id else {
            PendingEdit.save([], for: c.id)
            forgetLists(of: c.id)
            return computers.remove(c.id)
        }
        letGo()
        computers.remove(c.id)
        output = .phone
        // The last one's library and unsent changes stay, for when it's linked again.
        if let next = computers.current { takeLists(of: next.id) }
        useCurrent()
        Task { await refresh() }
    }

    /// Each computer may be signed in to another account: its library, and playlist changes
    /// it hasn't been told, are put away with it and never go to another.
    private func keepLists(of id: UUID) {
        store.move("library", to: "library-\(id)", as: Library.self)
        store.move("pc-lists", to: "pc-lists-\(id)", as: [OfflineList].self)
        PendingEdit.save(pendingEdits, for: id)
        pendingEdits = []
    }

    private func takeLists(of id: UUID) {
        store.move("library-\(id)", to: "library", as: Library.self)
        store.move("pc-lists-\(id)", to: "pc-lists", as: [OfflineList].self)
        pendingEdits = PendingEdit.saved(for: id)
        PendingEdit.save([], for: id)
    }

    private func forgetLists(of id: UUID) {
        store.forget("library-\(id)")
        store.forget("pc-lists-\(id)")
    }

    /// Asked while they're listed: which of the other computers are open, and what they play.
    func lookAtOthers() async {
        await withTaskGroup(of: Void.self) { group in
            for c in computers.all where c.id != computers.current?.id {
                let client = client(c)
                group.addTask { @MainActor [weak self] in
                    let new: OtherComputer
                    do {
                        let state = try await client.state()
                        if let name = state.computer { self?.called(c.id, name) }
                        new = .open(playing: state.playing && !state.title.isEmpty ? state.title : nil)
                    } catch is CancellationError {
                        return
                    } catch {
                        new = error as? LinkError == .unlinked ? .unlinked : .away
                    }
                    guard let self, self.computers[c.id] != nil, self.computers.current?.id != c.id, self.others[c.id] != new else { return }
                    self.others[c.id] = new
                }
            }
        }
    }

    private func called(_ id: UUID, _ name: String) {
        var all = computers
        if all.name(id, name) { computers = all }
    }

    /// The music goes to `c`, from this iPhone or from the computer in use, and `c` is the one used.
    func move(to c: LinkedComputer) {
        guard c.id != computers.current?.id else { return move(to: .computer) }
        guard moving == nil, staysHere() else { return }
        let new = client(c)
        let from = output == .computer && connected && pc?.playing == true ? computer : nil
        moving = .computer
        movingTo = c
        Task {
            do {
                var state = try await new.state()
                if let from {
                    let now = try await from.state()
                    if let i = now.index, now.queue.indices.contains(i) {
                        try await new.play(now.queue, index: i, at: now.position_ms / 1000)
                        try? await from.send(.pause)
                        try? await Task.sleep(for: .milliseconds(500))
                        state = (try? await new.state()) ?? state
                    }
                }
                (moving, movingTo) = (nil, nil)
                use(c, state: state)
                if output == .phone { giveToComputer() }
            } catch {
                self.error = error as? LinkError == .notFound ? "Can't reach \(c.shownName). Is Reiner's Music open on it?" : error.localizedDescription
                (moving, movingTo) = (nil, nil)
            }
        }
    }

    /// The server's client made, or let go of, as `useServer` says.
    private func switchServer() {
        inboxTask?.cancel()
        server = useServer ? serverLink.map { PCClient(link: $0, name: name) } : nil
        serverUp = false
        devices = []
        accountAskedAt = nil
        startAccount()
        Task { await checkServer() }
    }

    func unlinkServer() {
        serverLink = nil
        server = nil
        serverUp = false
        Keychain.save(nil as PairLink?, as: .server)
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
        // Told even with the server switched off here: it's what signing out is.
        let server = server ?? serverLink.map { PCClient(link: $0, name: name) }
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
            let new = try await server.devices().devices.filter { !$0.me }
            if new != devices { devices = new }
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
        if jam.guest { jam.leave() }
        if output == .computer, connected { tell(.pause) }
        ask += 1
        let this = ask
        output = .phone
        queue = songs
        index = i
        loading = true
        Task {
            do {
                let url = try await store.fetch(songs[i], from: direct ?? getter)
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
        guard let server, staysHere() else { return }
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
            try await server.reachable()
            // It may have been switched off or unlinked meanwhile.
            if self.server === server, !serverUp { serverUp = true }
        } catch is CancellationError {
        } catch {
            if self.server === server, serverUp { serverUp = false }
        }
    }

    /// Runs while the app is on screen.
    func follow() async {
        while !Task.isCancelled {
            await refresh()
            lookedOnce = true
            await syncAccount()
            // Downloads left when the app closed, or when the connection went.
            if store.hasLeft, net || online { resumeDownloads() }
            // What Discord plays, for its volume: it may have ended or been turned down there.
            if !discord.playing.isEmpty, Date().timeIntervalSince(discordAskedAt) > 5 {
                discordAskedAt = Date()
                Task { await discord.refresh() }
            }
            // On its own: a long playlist mustn't hold up the rest.
            Task { await checkLists() }
            // Often enough for the computer's "Play on" to be quick to answer.
            try? await Task.sleep(for: .seconds(output == .computer ? 1 : 2))
        }
    }

    private var discordAskedAt = Date.distantPast
    /// When the downloaded playlists were last looked over; nil to do it now.
    private var listsCheckedAt: Date?
    private var checkingLists = false

    /// Back on screen: songs may have been added elsewhere meanwhile.
    func cameBack() { listsCheckedAt = nil }

    /// Songs added to a downloaded playlist, here or anywhere else, download by themselves:
    /// looked for when the app opens and every 5 minutes after.
    private func checkLists() async {
        guard net || connected, !checkingLists, store.resyncing == nil,
              listsCheckedAt.map({ Date().timeIntervalSince($0) > 300 }) ?? true else { return }
        checkingLists = true
        defer { checkingLists = false }
        listsCheckedAt = Date()
        var new: [Song] = []
        // An album doesn't change, and YouTube's own mixes change all the time: those stay as
        // downloaded. One that can't be had now is looked at next time.
        for list in store.lists where list.card.kind != "album" && !list.card.changesByItself && !waits(list.id) {
            let card = list.card
            guard let songs = try? await fetch({ try await $0.list(card) }).songs else { continue }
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
            // Another may be used by now.
            guard self.computer === computer else { return }
            if let id = computers.current?.id, let name = state.computer { called(id, name) }
            pc = state
            heardAt = Date()
            if !connected { connected = true }
            misses = 0
            if !pendingEdits.isEmpty, !sendingEdits { Task { await sendEdits() } }
            if server != nil, serverAskedAt.map({ Date().timeIntervalSince($0) > 30 }) ?? true {
                Task { await checkServer() }
            }
            // Opened while the computer plays and nothing plays here: that's what's shown.
            if !heardOnce {
                heardOnce = true
                if output == .phone, !player.isLoaded, state.playing { output = .computer }
            }
            // Sent here from the computer's "Play on".
            if let count = state.handoff {
                if let before = handoff, count > before, !loading, !jam.active { takeFromComputer(play: true) }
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
            guard self.computer === computer else { return }
            let was = connected
            if connected { connected = false }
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
    var computerName: String { movingTo?.shownName ?? pc?.computer ?? computers.current?.shownName ?? "Computer" }

    var shownQueue: [Song] { output == .phone ? queue : pc?.queue ?? [] }
    var shownIndex: Int? { output == .phone ? index : pc?.index }

    /// Plays `songs` from the one at `i`. `whole`, when a list's Play was pressed rather than
    /// one of its songs; `card` is the list, to keep it as one if it's downloaded.
    func play(_ songs: [Song], at i: Int, whole: Bool = false, card: ListCard? = nil) {
        guard songs.indices.contains(i) else { return }
        if jam.guest {
            if whole, songs.count > 1 { return added = "In a jam, add songs one at a time" }
            return jam.ask(songs[i].id == current?.id ? .toggle : .add(songs[i], jam.sound))
        }
        if output == .computer, connected {
            // A long list goes as far as it'll be heard.
            let first = max(0, i - 20)
            let some = Array(songs[first ..< min(songs.count, i + 480)])
            tell { try await $0.play(some, index: i - first, at: 0) }
            return
        }
        // Without the computer or the server, only what's on the phone can play.
        guard playsAny else {
            let here = songs.enumerated().filter { store.isHere($0.element) }
            guard let at = here.firstIndex(where: { whole || $0.offset == i }) else {
                return offer(songs, at: i, whole: whole, card: card)
            }
            if whole, here.count < songs.count { added = "Playing the \(here.count) on this iPhone" }
            output = .phone
            queue = here.map(\.element)
            start(at)
            return
        }
        output = .phone
        queue = songs
        start(i)
    }

    // MARK: Songs that aren't here

    /// A song (or a whole list) that has to be downloaded before it plays.
    struct PlayAsk: Identifiable {
        let id = UUID()
        let songs: [Song]
        let index: Int
        let whole: Bool
        let card: ListCard?
        var song: Song { songs[index] }
    }

    private func offer(_ songs: [Song], at i: Int, whole: Bool = false, card: ListCard? = nil) {
        guard net else {
            error = whole ? "You're offline, and none of these songs are on this iPhone." : "You're offline, and this song isn't on this iPhone."
            return
        }
        let new = PlayAsk(songs: songs, index: i, whole: whole && songs.count > 1, card: card)
        guard !lookedOnce, link != nil || server != nil else { return asking = new }
        // Just opened: the computer or the server may be about to answer.
        Task {
            for _ in 0 ..< 40 where !lookedOnce { try? await Task.sleep(for: .milliseconds(100)) }
            if online { play(songs, at: i, whole: whole, card: card) } else { asking = new }
        }
    }

    /// Why it can't just play.
    var whyNotDirect: String {
        let computer = link == nil ? "No computer is linked" : "\(computerName) isn't open"
        let server = serverLink == nil ? "the server is a Premium feature" : useServer ? "the server doesn't answer" : "the server is switched off in Settings"
        return "\(computer), and \(server)."
    }

    /// Gets the song asked about, then plays it: kept, or for this time only.
    func get(_ asked: PlayAsk, keep: Bool) {
        asking = nil
        ask += 1
        let this = ask
        getting = asked.song
        Task {
            defer { if this == ask { getting = nil } }
            do {
                if keep {
                    try await store.keepNow(asked.song, from: getter)
                } else {
                    try await store.getOnce(asked.song, from: getter)
                }
                guard this == ask else { return }
                let here = asked.songs.enumerated().filter { store.isHere($0.element) }
                guard let at = here.firstIndex(where: { $0.offset == asked.index }) else { return }
                output = .phone
                queue = here.map(\.element)
                start(at)
                if !keep { added = "Plays once, then it's removed" }
            } catch is CancellationError {
            } catch {
                if this == ask { self.error = "\(asked.song.title) didn't download: \(error.localizedDescription)" }
            }
        }
    }

    /// Every song asked about, kept; the first plays once it's here.
    func getAll(_ asked: PlayAsk) {
        if let card = asked.card { store.keepList(card, songs: asked.songs) }
        get(asked, keep: true)
        download(asked.songs.enumerated().filter { $0.offset != asked.index }.map(\.element))
    }

    /// Songs that can go in the queue: with nothing to play straight from, those here.
    private func queueable(_ songs: [Song]) -> [Song] {
        let songs = songs.filter { !$0.id.isEmpty }
        guard output == .phone, !playsAny else { return songs }
        let here = songs.filter(store.isHere)
        if here.isEmpty, !songs.isEmpty { error = "Download \(songs.count == 1 ? "this song" : "these songs") first, then add to the queue." }
        return here
    }

    // MARK: Queue

    /// Whether the queue here can be changed: the computer's is changed on the computer.
    var queueEditable: Bool { output == .phone && !jam.guest }

    /// Right after the song playing now, in their order.
    func playNext(_ songs: [Song]) {
        if jam.guest { return addToRoom(songs) { .next($0, jam.sound) } }
        let songs = queueable(songs)
        guard !songs.isEmpty else { return }
        guard queueEditable, let index, !queue.isEmpty else { return play(songs, at: 0) }
        queue.insert(contentsOf: songs, at: index + 1)
        added = songs.count == 1 ? "Playing next: \(songs[0].title)" : "Playing next: \(songs.count) songs"
    }

    /// At the end of the queue.
    func addToQueue(_ songs: [Song]) {
        if jam.guest { return addToRoom(songs) { .add($0, jam.sound) } }
        let songs = queueable(songs)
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
        Disk.shared.write(saved, to: Self.queueFile)
    }

    func playShuffled(_ songs: [Song], card: ListCard? = nil) {
        guard !songs.isEmpty else { return }
        shuffle = true
        play(songs.shuffled(), at: 0, whole: true, card: card)
    }

    func toggle() {
        if jam.guest { return toggleInRoom() }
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
        if jam.guest { return jam.ask(.skip) }
        if output == .computer { return tell(.next) }
        if let i = following() { start(i, asks: false) }
    }

    func previous() {
        if jam.guest { return jam.ask(.prev) }
        if output == .computer { return tell(.prev) }
        guard let index else { return }
        if player.position > 3 || index == 0 { player.seek(0) } else { start(index - 1) }
    }

    func seek(_ seconds: Double) {
        if jam.guest { return jam.ask(.seek(seconds)) }
        if output == .computer { tell(.seek(seconds)) } else { player.seek(seconds) }
    }

    func jump(_ i: Int) {
        if jam.guest { return jam.ask(.jump(i)) }
        if output == .computer { tell(.jump(i + (pc?.offset ?? 0))) } else { start(i) }
    }

    private func following() -> Int? {
        guard let index else { return nil }
        if shuffle, !jam.active, queue.count > 1 { return queue.indices.filter { $0 != index && (playsAny || store.isHere(queue[$0])) }.randomElement() }
        return queue.indices.contains(index + 1) ? index + 1 : nil
    }

    private func finished() {
        if jam.guest {
            // Straight on: a silence while the host's word comes could put the app to sleep.
            guard let index, queue.indices.contains(index + 1) else { return player.stop() }
            jam.ended(queue[index].id)
            return start(index + 1)
        }
        if repeatOne, let index { return start(index) }
        if let i = following() {
            start(i, asks: false)
        } else {
            player.stop()
            store.endOnce()
            showOnLockScreen()
        }
    }

    /// `asks`: a song that isn't here and can't be had asks how to get it; else it's skipped.
    private func start(_ i: Int, asks: Bool = true) {
        guard queue.indices.contains(i) else { return }
        let song = queue[i]
        if !playsAny, !store.isHere(song) {
            if asks { return offer(queue, at: i) }
            if let next = queue.indices.first(where: { $0 > i && store.isHere(queue[$0]) }) { return start(next) }
            player.stop()
            store.endOnce()
            showOnLockScreen()
            return
        }
        index = i
        ask += 1
        getting = nil
        let this = ask
        let after = shuffle || !queue.indices.contains(i + 1) ? nil : queue[i + 1]
        loading = true
        player.stop()
        store.endOnce(except: song.id)
        jam.hear()
        showOnLockScreen()
        let from = direct
        let any = jam.active
        Task {
            do {
                let url = try await url(of: song, from: from, any: any)
                guard this == ask else { return }
                loading = false
                if let host = jam.place(in: song.id) {
                    try player.play(url, at: host.position(), paused: !host.playing || pausedHere)
                } else {
                    try player.play(url)
                }
            } catch {
                guard this == ask else { return }
                loading = false
                self.error = error.localizedDescription
                return
            }
            // The one after, ready: in the background iOS allows no silence to fetch it in.
            if let after, from != nil || any { _ = try? await url(of: after, from: from, any: any) }
        }
    }

    /// `any`: in a jam, one that isn't here and can't come from the computer or the server is
    /// got by this iPhone for one time.
    private func url(of song: Song, from: FirstOf?, any: Bool) async throws -> URL {
        if any, from == nil, !store.isHere(song) { try await store.getOnce(song, from: getter) }
        return try await store.fetch(song, from: from)
    }

    // MARK: Jam

    /// The room's music plays here: nothing else, and nowhere else.
    func joinedJam(hosting: Bool) {
        if output == .computer {
            tell(.pause)
            output = .phone
        }
        asking = nil
        pausedHere = false
        if hosting {
            // The room sees one order: what was to come by chance is put in one.
            if shuffle, let index { queue = Array(queue[...index]) + queue[(index + 1)...].shuffled() }
        } else {
            ask += 1
            loading = false
            player.stop()
        }
        (shuffle, repeatOne) = (false, false)
    }

    /// Paused on this iPhone only, as a guest: the jam goes on without it.
    private var pausedHere = false

    /// A guest who may not pause the jam pauses it here.
    private func toggleInRoom() {
        if pausedHere {
            pausedHere = false
            jam.follow()
        } else if jam.control {
            jam.ask(.toggle)
        } else if player.playing {
            pausedHere = true
            player.pause()
            added = "Paused here. The jam goes on"
        }
    }

    private func addToRoom(_ songs: [Song], _ how: (Song) -> JamCommand) {
        guard songs.count == 1, let song = songs.first, !song.id.isEmpty else { return added = "In a jam, add songs one at a time" }
        jam.ask(how(song))
    }

    /// The host's queue, as a guest; what plays follows (`followRoom`).
    func setRoomQueue(_ songs: [Song], index i: Int) {
        let playing = current?.id
        queue = songs
        index = songs.isEmpty ? nil : i
        if songs.isEmpty {
            ask += 1
            loading = false
            player.stop()
            store.endOnce()
        } else if !pausedHere, let playing, loading || player.isLoaded, songs[i].id != playing {
            // Still on the one before till it's followed.
            if let was = songs.firstIndex(where: { $0.id == playing }) { index = was } else { start(i) }
        }
    }

    /// Someone's song, as the host.
    func putInRoom(_ song: Song, at place: Int) {
        guard index != nil, !queue.isEmpty else {
            queue = [song]
            return start(0)
        }
        queue.insert(song, at: min(max(place, 0), queue.count))
    }

    /// As a guest: the host's song, where the host is in it.
    func followRoom(_ tick: JamTick) {
        guard let i = index.flatMap({ queue.indices.contains($0) && queue[$0].id == tick.vid ? $0 : nil }) ?? queue.firstIndex(where: { $0.id == tick.vid }) else { return }
        guard !pausedHere else {
            if index != i {
                player.stop()
                index = i
                showOnLockScreen()
            }
            return
        }
        // On its way: it starts from where the host is by then.
        if loading, index == i { return }
        guard index == i, player.isLoaded else { return start(i) }
        do {
            if tick.playing, !player.playing { try player.resume() } else if !tick.playing, player.playing { player.pause() }
        } catch { self.error = error.localizedDescription }
        // Close enough isn't heard; a jump is.
        if abs(player.position - tick.position()) > 0.35 { player.seek(tick.position()) }
    }

    /// Whether the music may go to another device: a jam's stays on this iPhone.
    private func staysHere() -> Bool {
        if jam.active { error = "You're in a jam. Leave it to play on another device." }
        return !jam.active
    }

    // MARK: Moving the music

    /// Whether the computer is playing something that could come here.
    var computerPlaying: Bool { connected && pc?.playing == true && pc?.current != nil }

    func move(to new: Output) {
        guard moving == nil, new == .phone && output == .phone || staysHere() else { return }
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
            jam.leave()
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
        if new != outputs { outputs = new }
    }

    /// The computer plays on `out`; what plays here goes on there.
    func playOnComputer(_ out: Outputs.Output) {
        guard let computer, moving == nil, staysHere() else { return }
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

    /// The account's devices that aren't computers linked here, which are listed on their own.
    var otherDevices: [AccountDevice] {
        var here = Set(computers.all.filter { if case .open = others[$0.id] { true } else { false } }.compactMap(\.name))
        if connected, let name = pc?.computer { here.insert(name) }
        return devices.filter { $0.kind == "iphone" || !here.contains($0.name) }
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
                let url = try await store.fetch(song, from: direct)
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

    /// When downloads were last taken up again: not over and over while nothing answers.
    private var resumedAt: Date?

    private func resumeDownloads() {
        if let at = resumedAt, Date().timeIntervalSince(at) < 10 { return }
        resumedAt = Date()
        store.resume(from: getter) { [weak self] song, problem in
            self?.error = "\(song.title) didn't download: \(problem.localizedDescription)"
        }
    }

    /// Off screen: iOS gives downloads under way about half a minute more.
    func leaving() {
        Disk.shared.flush()
        guard store.hasLeft || !store.downloading.isEmpty else { return }
        var task = UIBackgroundTaskIdentifier.invalid
        let end = { @MainActor in
            guard task != .invalid else { return }
            UIApplication.shared.endBackgroundTask(task)
            task = .invalid
        }
        task = UIApplication.shared.beginBackgroundTask { MainActor.assumeIsolated { end() } }
        Task {
            while task != .invalid, store.hasLeft || !store.downloading.isEmpty { try? await Task.sleep(for: .seconds(1)) }
            end()
        }
    }

    /// Downloads looked over and set right: see `SongStore.resync`.
    func resync() async {
        guard net || online else {
            error = "You're offline. Resync needs a connection."
            return
        }
        // Lists from where they're yours; the songs from this iPhone.
        let lists: [any MusicSource] = (connected ? [computer].compactMap { $0 } : []) + pages.sources
        await store.resync(from: FirstOf(lists), getter: getter) { [weak self] song, problem in
            self?.error = "\(song.title) didn't download: \(problem.localizedDescription)"
        }
    }

    func download(_ songs: [Song]) {
        guard net || online else {
            error = "You're offline. Downloads need a connection."
            return
        }
        store.download(songs, from: getter) { [weak self] song, problem in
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
            guard let self, !self.playing else { return }
            self.toggle()
        }
        on(center.pauseCommand) { [weak self] in
            guard let self else { return }
            if self.jam.guest { if self.player.playing { self.toggle() } } else { self.player.pause() }
        }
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
            MPNowPlayingInfoPropertyPlaybackRate: player.playing ? player.heard.speed : 0,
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
            guard let image = await Pictures.shared.load(url, pixels: 1000),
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
