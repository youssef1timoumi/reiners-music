import AVFoundation
import Combine
import LinkCore
import MediaPlayer
import SwiftUI

// The volume of music that plays away from this iPhone: on the computer (and whatever
// speaker it plays on), or on Discord. While it does and the app is on screen, the volume
// buttons turn that up and down, and this iPhone's own volume stays where it was.

@MainActor
final class FarVolume: ObservableObject {
    enum Place: Hashable { case computer, discord(String) }

    /// Where the volume buttons go; nil when that's this iPhone, as always.
    @Published private(set) var place: Place?
    /// Shown for a moment after a button is pressed.
    @Published private(set) var showing = false
    /// Asked for here and not yet told back: a slider doesn't jump to what it was before.
    @Published private var wanted: [Place: Double] = [:]

    private unowned let model: AppModel
    private let buttons = VolumeButtons()
    private var changes: AnyCancellable?
    private var sending: Set<Place> = []
    private var again: Set<Place> = []
    private var lastAsk: [Place: Date] = [:]
    private var hide: Task<Void, Never>?
    /// The app is on screen: else the buttons aren't taken.
    var active = false { didSet { if active != oldValue { look() } } }

    init(_ model: AppModel) {
        self.model = model
        buttons.pressed = { [weak self] up in self?.press(up) }
        buttons.taken = { [weak self] in self?.model.player.lendSound() }
        changes = Publishers.Merge3(model.objectWillChange, model.discord.objectWillChange, model.player.objectWillChange)
            .throttle(for: .milliseconds(200), scheduler: DispatchQueue.main, latest: true)
            .sink { [weak self] in MainActor.assumeIsolated { self?.look() } }
    }

    /// The view that takes the volume buttons, for the bottom of the window.
    var taker: UIView { buttons.view }

    var name: String {
        switch place {
        case .computer: model.computerName
        case .discord(let id): model.discord.playing.first { $0.id == id }.map { plainChannel($0.name) } ?? "Discord"
        case nil: ""
        }
    }

    /// 0 to 1; nil for one that doesn't say.
    func level(_ place: Place) -> Double? {
        if let mine = wanted[place] { return mine }
        switch place {
        case .computer: return model.pc?.volume
        case .discord(let id): return model.discord.playing.first { $0.id == id }?.volume
        }
    }

    func set(_ level: Double, at place: Place) {
        wanted[place] = min(max(level, 0), 1)
        lastAsk[place] = Date()
        send(place)
    }

    private func press(_ up: Bool) {
        guard let place, let level = level(place) else { return }
        set(level + (up ? 1 : -1) / 16, at: place)
        showing = true
        hide?.cancel()
        hide = Task {
            try? await Task.sleep(for: .seconds(1.6))
            if !Task.isCancelled { showing = false }
        }
    }

    private func look() {
        let new = active ? find() : nil
        guard new != place else { return }
        place = new
        if new == nil { showing = false }
        new == nil ? buttons.stop() : buttons.start()
    }

    private func find() -> Place? {
        let computer: Place? = model.output == .computer && model.connected && model.pc != nil ? .computer : nil
        if computer != nil, model.playing { return computer }
        if !model.player.playing, !model.loading,
           let list = model.discord.playing.first(where: { !$0.paused && $0.volume != nil }) { return .discord(list.id) }
        return computer
    }

    /// The last level asked for, a few times a second at most.
    private func send(_ place: Place) {
        guard sending.insert(place).inserted else {
            again.insert(place)
            return
        }
        Task {
            repeat {
                again.remove(place)
                guard let level = wanted[place] else { break }
                switch place {
                case .computer: try? await model.computer?.send(.volume(level))
                case .discord(let id): await model.discord.setVolume(level, of: id)
                }
                try? await Task.sleep(for: .milliseconds(place == .computer ? 120 : 300))
            } while again.contains(place)
            sending.remove(place)
            // By then it has said what it is: from here on that's what's shown.
            try? await Task.sleep(for: .seconds(2.5))
            if !sending.contains(place), Date().timeIntervalSince(lastAsk[place] ?? .distantPast) >= 2.4 { wanted[place] = nil }
        }
    }
}

/// Hears the volume buttons. iOS gives apps no such thing: the iPhone's volume is watched
/// instead, and put back after each press.
@MainActor
private final class VolumeButtons {
    var pressed: (_ up: Bool) -> Void = { _ in }
    /// The sound session was changed for this: the player sets it up again before it plays.
    var taken: () -> Void = {}
    /// While it's in the window, iOS doesn't show its own volume display.
    let view: UIView = {
        let box = UIView(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
        box.clipsToBounds = true
        return box
    }()

    private var volume: MPVolumeView?
    private var watch: NSKeyValueObservation?
    /// What the iPhone's volume was, and what it's kept at: off either end, where a press
    /// one way would change nothing.
    private var own: Float = 0
    private var kept: Float = 0
    private var last: Float = 0
    private var route = ""

    private static var routeNow: String { AVAudioSession.sharedInstance().currentRoute.outputs.map(\.uid).joined(separator: " ") }

    func start() {
        guard watch == nil else { return }
        let session = AVAudioSession.sharedInstance()
        // Told of the volume only while active; another app's music goes on.
        try? session.setCategory(.playback, mode: .default, options: .mixWithOthers)
        try? session.setActive(true)
        taken()
        let volume = MPVolumeView(frame: CGRect(x: -2000, y: -2000, width: 200, height: 40))
        view.addSubview(volume)
        self.volume = volume
        rebase()
        watch = session.observe(\.outputVolume, options: [.new]) { [weak self] _, change in
            guard let new = change.newValue else { return }
            Task { @MainActor [weak self] in self?.changed(to: new) }
        }
    }

    func stop() {
        guard watch != nil else { return }
        watch = nil
        // Left as it was found.
        if kept != own, route == Self.routeNow { slider?.value = own }
        // After that has gone through.
        let old = volume
        volume = nil
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { old?.removeFromSuperview() }
    }

    private var slider: UISlider? { volume?.subviews.lazy.compactMap { $0 as? UISlider }.first }

    /// Each output has a volume of its own: a new one (headphones) starts over.
    private func rebase() {
        route = Self.routeNow
        own = AVAudioSession.sharedInstance().outputVolume
        kept = min(max(own, 1 / 16), 15 / 16)
        last = own
        if kept != own { putBack(after: 0.4) }
    }

    private func changed(to new: Float) {
        guard watch != nil else { return }
        guard route == Self.routeNow else { return rebase() }
        let before = last
        last = new
        guard abs(new - kept) > 0.01, abs(new - before) > 0.005 else { return }
        pressed(new > before)
        putBack(after: 0.05)
    }

    private func putBack(after seconds: Double) {
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.watch != nil, self.route == Self.routeNow else { return }
                self.slider?.value = self.kept
            }
        }
    }
}

/// At the bottom of the window for as long as the volume buttons are for somewhere else.
struct VolumeTaker: View {
    @ObservedObject var far: FarVolume

    var body: some View {
        if far.place != nil {
            Box(view: far.taker).frame(width: 1, height: 1).allowsHitTesting(false).accessibilityHidden(true)
        }
    }

    private struct Box: UIViewRepresentable {
        let view: UIView
        func makeUIView(context: Context) -> UIView { view }
        func updateUIView(_ view: UIView, context: Context) {}
    }
}

/// What a press of the buttons did, and where.
struct VolumeNote: View {
    @ObservedObject var far: FarVolume

    var body: some View {
        ZStack {
            if far.showing, let place = far.place, let level = far.level(place) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        Image(systemName: place == .computer ? "desktopcomputer" : "headphones")
                        Text(far.name).lineLimit(1)
                        Spacer(minLength: 12)
                        Text("\(Int((level * 100).rounded()))%").monospacedDigit()
                    }
                    .font(.footnote.weight(.semibold))
                    GeometryReader { box in
                        ZStack(alignment: .leading) {
                            Capsule().fill(.black.opacity(0.15))
                            Capsule().fill(.black).frame(width: box.size.width * level)
                        }
                    }
                    .frame(height: 5)
                }
                .foregroundStyle(.black)
                .padding(.horizontal, 16).padding(.vertical, 12)
                .frame(maxWidth: 260)
                .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(.white))
                .shadow(color: .black.opacity(0.4), radius: 12, y: 4)
                .padding(.horizontal, 24)
                .transition(.move(edge: .top).combined(with: .opacity))
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Volume on \(far.name)")
                .accessibilityValue("\(Int((level * 100).rounded())) percent")
            }
        }
        .animation(.spring(duration: 0.3), value: far.showing)
        .animation(.easeOut(duration: 0.12), value: far.place.flatMap { far.level($0) })
        .allowsHitTesting(false)
    }
}

/// The volume at `place`, to drag. Nothing for one that doesn't say its volume.
struct VolumeBar: View {
    @ObservedObject var far: FarVolume
    let place: FarVolume.Place
    var tint: Color = .white

    var body: some View {
        if let level = far.level(place) {
            HStack(spacing: 12) {
                Image(systemName: level == 0 ? "speaker.slash.fill" : "speaker.fill").frame(width: 18)
                Slider(value: Binding(get: { level }, set: { far.set($0, at: place) }), in: 0 ... 1).tint(tint)
                Image(systemName: "speaker.wave.3.fill").frame(width: 22)
            }
            .font(.caption)
            .foregroundStyle(.white.opacity(0.7))
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Volume")
        }
    }
}

/// The player's volume bar, while the music is somewhere else.
struct FarVolumeBar: View {
    @ObservedObject var far: FarVolume

    var body: some View {
        if let place = far.place { VolumeBar(far: far, place: place) }
    }
}
