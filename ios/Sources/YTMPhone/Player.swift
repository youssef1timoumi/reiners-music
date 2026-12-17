import AVFoundation
import LinkCore

/// Plays one file at a time on the phone, slowed like a record and with reverb if asked.
@MainActor
final class Player: ObservableObject {
    @Published private(set) var playing = false
    /// 1 is the song's own speed; the pitch goes with it.
    @Published var speed: Float {
        didSet {
            varispeed.rate = speed
            UserDefaults.standard.set(speed, forKey: "speed")
        }
    }
    /// 0 to 100.
    @Published var reverbAmount: Float {
        didSet {
            reverb.wetDryMix = reverbAmount
            UserDefaults.standard.set(reverbAmount, forKey: "reverb")
        }
    }

    var onFinished: () -> Void = {}
    var onChange: () -> Void = {}

    private let engine = AVAudioEngine()
    private let node = AVAudioPlayerNode()
    private let varispeed = AVAudioUnitVarispeed()
    private let reverb = AVAudioUnitReverb()
    private var file: AVAudioFile?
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
        let saved = UserDefaults.standard
        speed = saved.object(forKey: "speed") as? Float ?? 1
        reverbAmount = saved.object(forKey: "reverb") as? Float ?? 0
        engine.attach(node)
        engine.attach(varispeed)
        engine.attach(reverb)
        reverb.loadFactoryPreset(.largeHall)
        reverb.wetDryMix = reverbAmount
        varispeed.rate = speed
        watch()
    }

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

    func play(_ url: URL, at seconds: Double = 0) throws {
        let new = try AVAudioFile(forReading: url)
        stop()
        file = new
        let format = new.processingFormat
        engine.connect(node, to: varispeed, format: format)
        engine.connect(varispeed, to: reverb, format: format)
        engine.connect(reverb, to: engine.mainMixerNode, format: format)
        held = min(max(seconds, 0), duration)
        try resume()
    }

    func resume() throws {
        guard file != nil, !playing else { return }
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playback, mode: .default)
        try session.setActive(true)
        if !engine.isRunning { try engine.start() }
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
                    self.resumeAfterInterruption = self.playing
                    self.pause()
                } else if self.resumeAfterInterruption {
                    self.resumeAfterInterruption = false
                    if options.contains(.shouldResume) { try? self.resume() }
                }
            }
        }
        center.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] note in
            let gone = (note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt) == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue
            MainActor.assumeIsolated {
                if gone { self?.pause() }
            }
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
