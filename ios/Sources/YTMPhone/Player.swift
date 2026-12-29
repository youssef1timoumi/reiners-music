import AVFoundation
import LinkCore

/// Plays one file at a time on the phone, slowed like a record and with reverb and bass if asked.
@MainActor
final class Player: ObservableObject {
    @Published private(set) var playing = false
    /// Your own sound: for every song, until it's changed.
    @Published var sound: SoundMix {
        didSet {
            guard sound != oldValue else { return }
            Self.save(sound, "sound")
            hear()
        }
    }
    /// The sound saved to come back to.
    @Published var myMix: SoundMix? { didSet { Self.save(myMix, "my mix") } }
    /// In a jam: each song sounds as whoever added it listens, for everyone.
    @Published private(set) var together = false
    @Published private(set) var roomSound: SoundMix?

    /// What's heard now.
    var heard: SoundMix { together ? roomSound ?? .original : sound }

    func join(_ sound: SoundMix?) {
        guard !together || roomSound != sound else { return }
        (together, roomSound) = (true, sound)
        hear()
        onChange()
    }

    func leaveRoom() {
        guard together else { return }
        (together, roomSound) = (false, nil)
        hear()
        onChange()
    }

    private func hear() {
        let now = heard
        let keeps = now.keepPitch && now.speed != 1
        varispeed.rate = keeps ? 1 : Float(now.speed)
        stretch.rate = keeps ? Float(now.speed) : 1
        stretch.bypass = !keeps
        shelf.bands[0].gain = Float(now.bassDB)
        shelf.bypass = now.bass == 0
        if now.room != room {
            room = now.room
            reverb.loadFactoryPreset(room == .room ? .mediumRoom : room == .hall ? .largeHall : .cathedral)
        }
        reverb.wetDryMix = Float(now.wet * 100)
        // What bass and reverb add up to past full scale is caught, not cut off.
        limiter.bypass = now.bass == 0 && now.reverb == 0
    }

    private static func saved(_ key: String) -> SoundMix? {
        UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(SoundMix.self, from: $0) }
    }

    private static func save(_ mix: SoundMix?, _ key: String) {
        UserDefaults.standard.set(mix.flatMap { try? JSONEncoder().encode($0) }, forKey: key)
    }

    var onFinished: () -> Void = {}
    var onChange: () -> Void = {}
    /// Stopped by a call or unplugged headphones, or going on after one.
    var onHeld: (Bool) -> Void = { _ in }

    private let engine = AVAudioEngine()
    private let node = AVAudioPlayerNode()
    private let varispeed = AVAudioUnitVarispeed()
    /// For a speed that leaves the pitch.
    private let stretch = AVAudioUnitTimePitch()
    private let shelf = AVAudioUnitEQ(numberOfBands: 1)
    private let reverb = AVAudioUnitReverb()
    private let limiter = AVAudioUnitEffect(audioComponentDescription: AudioComponentDescription(
        componentType: kAudioUnitType_Effect, componentSubType: kAudioUnitSubType_PeakLimiter, componentManufacturer: kAudioUnitManufacturer_Apple,
        componentFlags: 0, componentFlagsMask: 0))
    private var room: SoundMix.Room?
    private var file: AVAudioFile?
    /// The format the chain is connected for.
    private var wired: AVAudioFormat?
    /// Whether iOS has given this app the sound: asking again for each song holds up the screen.
    private var hasSound = false
    /// Where in the song the node's own clock began, in seconds.
    private var start: Double = 0
    /// Where it was when last known: while it's paused, and once a call has stopped the
    /// engine, whose clock is gone by the time the app hears of it.
    private var held: Double = 0
    private var ticker: Timer?
    /// Tells the end of what plays now from the end of what a seek or a new song cut off.
    private var run = 0
    private var resumeAfterInterruption = false

    init() {
        let old = UserDefaults.standard
        // From before it was one setting: a speed, and a share of reverb.
        sound = Self.saved("sound") ?? SoundMix(speed: Double(old.object(forKey: "speed") as? Float ?? 1),
                                                reverb: SoundMix.reverb(wet: Double(old.object(forKey: "reverb") as? Float ?? 0) / 100))
        myMix = Self.saved("my mix")
        for part in chain { engine.attach(part) }
        shelf.bands[0].filterType = .lowShelf
        shelf.bands[0].frequency = 100
        shelf.bands[0].bypass = false
        hear()
        watch()
    }

    /// The song's way out, in order.
    private var chain: [AVAudioNode] { [node, varispeed, stretch, shelf, reverb, limiter] }

    var isLoaded: Bool { file != nil }

    var duration: Double {
        guard let file else { return 0 }
        return Double(file.length) / file.processingFormat.sampleRate
    }

    /// Seconds into the song, whatever the speed: the node comes before the varispeed.
    var position: Double {
        guard playing, engine.isRunning, let now = node.lastRenderTime, now.isSampleTimeValid,
              let time = node.playerTime(forNodeTime: now) else { return held }
        return min(max(start + Double(time.sampleTime) / time.sampleRate, 0), duration)
    }

    /// `paused`: ready at that place, and quiet.
    func play(_ url: URL, at seconds: Double = 0, paused: Bool = false) throws {
        let new = try AVAudioFile(forReading: url)
        stop()
        file = new
        let format = new.processingFormat
        // Most songs are alike: connecting it all again takes a moment.
        if format != wired {
            for (from, to) in zip(chain, chain.dropFirst() + [engine.mainMixerNode]) { engine.connect(from, to: to, format: format) }
            wired = format
        }
        held = min(max(seconds, 0), duration)
        if paused { onChange() } else { try resume() }
    }

    func resume() throws {
        guard file != nil, !playing else { return }
        if !hasSound { try takeSound() }
        if !engine.isRunning {
            // Taken away without a word: asked for again.
            do { try engine.start() } catch {
                try takeSound()
                try engine.start()
            }
        }
        schedule(from: held)
        node.play()
        playing = true
        ticker = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.held = self.position
            }
        }
        onChange()
    }

    /// The sound session was used for something else: it's set up again to play.
    func lendSound() { if !playing { hasSound = false } }

    private func takeSound() throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playback, mode: .default)
        try session.setActive(true)
        hasSound = true
    }

    func pause() {
        guard playing else { return }
        held = position
        halt()
        engine.pause()
        onChange()
    }

    func seek(_ seconds: Double) {
        guard file != nil else { return }
        held = min(max(seconds, 0), max(duration - 0.2, 0))
        if playing {
            schedule(from: held)
            node.play()
        }
        onChange()
    }

    func stop() {
        halt()
        file = nil
        held = 0
    }

    private func halt() {
        run += 1
        playing = false
        ticker?.invalidate()
        ticker = nil
        node.stop()
    }

    private func schedule(from seconds: Double) {
        guard let file else { return }
        run += 1
        node.stop()
        let first = min(AVAudioFramePosition(seconds * file.processingFormat.sampleRate), file.length)
        let left = file.length - first
        start = seconds
        let this = run
        let done: @Sendable () -> Void = { [weak self] in
            Task { @MainActor [weak self] in self?.ended(this) }
        }
        guard left > 0 else { return done() }
        node.scheduleSegment(file, startingFrame: first, frameCount: AVAudioFrameCount(left), at: nil, completionCallbackType: .dataPlayedBack) { @Sendable _ in done() }
    }

    private func ended(_ which: Int) {
        guard which == run else { return }
        halt()
        held = 0
        onFinished()
    }

    /// Calls, unplugged headphones, and a change of output.
    private func watch() {
        let center = NotificationCenter.default
        center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            let began = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt) == AVAudioSession.InterruptionType.began.rawValue
            let options = AVAudioSession.InterruptionOptions(rawValue: note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0)
            MainActor.assumeIsolated {
                guard let self else { return }
                if began {
                    self.hasSound = false
                    self.resumeAfterInterruption = self.playing
                    if self.playing { self.onHeld(true) }
                    self.pause()
                } else if self.resumeAfterInterruption {
                    self.resumeAfterInterruption = false
                    if options.contains(.shouldResume) {
                        try? self.resume()
                        self.onHeld(false)
                    }
                }
            }
        }
        center.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] note in
            let gone = (note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt) == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue
            MainActor.assumeIsolated {
                guard gone, let self else { return }
                if self.playing { self.onHeld(true) }
                self.pause()
            }
        }
        center.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.hasSound = false }
        }
        // The engine stops itself when the output's format changes.
        center.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.playing, !self.engine.isRunning else { return }
                self.halt()
                try? self.resume()
            }
        }
    }
}
