import LinkCore
import SwiftUI

/// How songs sound here: ready-made ways, your own mix, and each part by hand. The desktop
/// app's speed card has the same.
struct EffectsView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var player: Player
    @EnvironmentObject var jam: JamModel
    @State private var saved = 0

    private struct Way: Identifiable {
        let id: String
        let icon: String
        let mix: SoundMix

        static let all = [
            Way(id: "Original", icon: "music.note", mix: .original),
            Way(id: "Slowed + reverb", icon: "water.waves", mix: SoundMix(speed: 0.85, reverb: 55, room: .hall, bass: 30)),
            Way(id: "Daycore", icon: "moon.stars.fill", mix: SoundMix(speed: 0.75, reverb: 65, room: .bigHall, bass: 20)),
            Way(id: "Nightcore", icon: "bolt.fill", mix: SoundMix(speed: 1.25, room: .room, bass: 10)),
        ]
    }

    /// What a mix is called: one of the ready-made ways, your own, or neither.
    static func name(_ mix: SoundMix, mine: SoundMix?) -> String {
        if let mine, mine.sounds(like: mix) { return "My mix" }
        return Way.all.first { $0.mix.sounds(like: mix) }?.id ?? "Custom"
    }

    private var isMine: Bool { player.myMix?.sounds(like: player.sound) == true }

    var body: some View {
        VStack(spacing: 0) {
            SheetBar(title: "Sound", about: jam.active ? "Your songs play like this for the whole jam" : player.sound.isOriginal ? "Songs play just as they are" : player.sound.about)
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    VStack(spacing: 10) {
                        if let mine = player.myMix { myMix(mine) }
                        LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                            ForEach(Way.all) { one in
                                tile(one.icon, one.id, on: !isMine && one.mix.sounds(like: player.sound)) { pick(one.mix) }
                            }
                        }
                    }
                    Level(name: "Speed", shown: String(format: "%.2f×", player.sound.speed), value: speed, range: 0.5 ... 1.5, step: 0.01, home: 1) { model.showOnLockScreen() }
                    VStack(spacing: 14) {
                        Level(name: "Reverb", shown: player.sound.reverb == 0 ? "Off" : "\(player.sound.reverb)%", value: whole(\.reverb), range: 0 ... 100, step: 1, home: 0)
                        if player.sound.reverb > 0 { rooms.transition(.opacity) }
                    }
                    Level(name: "Bass", shown: player.sound.bass == 0 ? "Off" : "+\(player.sound.bass)%", value: whole(\.bass), range: 0 ... 100, step: 1, home: 0)
                    Toggle(isOn: $player.sound.keepPitch) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Keep the voice's pitch").font(.subheadline.weight(.semibold))
                            Text("Off, slower is deeper, like a record").font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                    .tint(.gold)
                }
                .padding(.horizontal, 20)
                .padding(.top, 8)
                .padding(.bottom, 20)
                .animation(.snappy(duration: 0.25), value: player.sound.reverb > 0)
                .animation(.snappy(duration: 0.25), value: player.myMix)
            }
            .scrollBounceBehavior(.basedOnSize)
            buttons
        }
        .presentationDetents([.fraction(0.82), .large])
        .presentationDragIndicator(.visible)
        .presentationBackground(Color.sheet)
        .sensoryFeedback(.selection, trigger: Self.name(player.sound, mine: player.myMix))
        .sensoryFeedback(.success, trigger: saved)
    }

    private func pick(_ mix: SoundMix) {
        withAnimation(.snappy(duration: 0.25)) { player.sound = mix }
        model.showOnLockScreen()
    }

    // MARK: Parts

    /// The one you saved, first and across.
    private func myMix(_ mine: SoundMix) -> some View {
        Button { pick(mine) } label: {
            HStack(spacing: 12) {
                Image(systemName: "heart.fill").font(.system(size: 16, weight: .semibold)).frame(width: 22)
                VStack(alignment: .leading, spacing: 2) {
                    Text("My mix").font(.subheadline.weight(.bold))
                    Text(mine.about).font(.caption).opacity(0.7).lineLimit(1)
                }
                Spacer(minLength: 0)
                if isMine { Image(systemName: "checkmark").font(.footnote.weight(.bold)) }
            }
            .padding(.horizontal, 14).frame(height: 60)
            .foregroundStyle(isMine ? .black : .white)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(isMine ? Color.gold : .white.opacity(0.08)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu { Button("Remove My mix", systemImage: "trash", role: .destructive) { player.myMix = nil } }
        .accessibilityAddTraits(isMine ? .isSelected : [])
    }

    private func tile(_ icon: String, _ name: String, on: Bool, _ tap: @escaping () -> Void) -> some View {
        Button(action: tap) {
            HStack(spacing: 10) {
                Image(systemName: icon).font(.system(size: 15, weight: .semibold)).frame(width: 22)
                Text(name).font(.subheadline.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.8)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14).frame(height: 52)
            .foregroundStyle(on ? .black : .white)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(on ? Color.gold : .white.opacity(0.08)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private var rooms: some View {
        HStack(spacing: 8) {
            ForEach(SoundMix.Room.allCases, id: \.self) { room in
                let on = player.sound.room == room
                Button { player.sound.room = room } label: {
                    Text(room == .room ? "Room" : room == .hall ? "Hall" : "Big hall").font(.footnote.weight(.semibold)).frame(maxWidth: .infinity).frame(height: 34)
                }
                .buttonStyle(Solid(fill: .white.opacity(on ? 0.9 : 0.08), ink: on ? .black : .white))
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
    }

    /// Always in reach under the sliders.
    private var buttons: some View {
        HStack(spacing: 10) {
            Button { pick(.original) } label: {
                Text("Reset").font(.subheadline.weight(.semibold)).frame(width: 96, height: 48)
            }
            .buttonStyle(Solid(fill: .white.opacity(0.09), ink: .white))
            Button {
                player.myMix = player.sound
                saved += 1
            } label: {
                Label(isMine ? "Saved as My mix" : "Save as My mix", systemImage: isMine ? "heart.fill" : "heart")
                    .font(.subheadline.weight(.bold)).contentTransition(.symbolEffect(.replace)).frame(maxWidth: .infinity).frame(height: 48)
            }
            .buttonStyle(Solid(fill: isMine ? .white.opacity(0.09) : .gold, ink: isMine ? .gold : .black))
            .disabled(isMine)
        }
        .opacity(player.sound.isOriginal ? 0.35 : 1)
        .disabled(player.sound.isOriginal)
        .padding(.horizontal, 20)
        .padding(.top, 12)
        .padding(.bottom, 8)
        .animation(.snappy(duration: 0.2), value: isMine)
    }

    private var speed: Binding<Double> {
        // Whole hundredths, for the ready-made ways to be found again.
        Binding(get: { player.sound.speed }, set: { player.sound.speed = ($0 * 100).rounded() / 100 })
    }

    private func whole(_ part: WritableKeyPath<SoundMix, Int>) -> Binding<Double> {
        Binding(get: { Double(player.sound[keyPath: part]) }, set: { player.sound[keyPath: part] = Int($0.rounded()) })
    }
}

/// A slider that fills from where the setting rests, and catches there.
struct Level: View {
    let name: String
    let shown: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double
    /// Where it changes nothing.
    let home: Double
    var done: () -> Void = {}
    /// Nil with no finger on it, then whether it goes across: up or down is a scroll, and leaves it alone.
    @GestureState private var across: Bool?
    @Environment(\.isEnabled) private var enabled

    private var dragging: Bool { across == true }

    private func part(_ value: Double) -> Double { (value - range.lowerBound) / (range.upperBound - range.lowerBound) }

    var body: some View {
        VStack(spacing: 6) {
            HStack {
                Text(name).font(.subheadline.weight(.semibold))
                Spacer()
                Text(shown).font(.subheadline.weight(.semibold).monospacedDigit()).foregroundStyle(value == home ? Color.secondary : Color.gold)
            }
            GeometryReader { box in
                let knob: CGFloat = 24, room = max(box.size.width - knob, 1)
                let at = knob / 2 + room * part(value), rest = knob / 2 + room * part(home)
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.14)).frame(height: 6)
                    Capsule().fill(Color.gold).frame(width: abs(at - rest), height: 6).offset(x: min(at, rest))
                    if home > range.lowerBound { Capsule().fill(.white.opacity(0.45)).frame(width: 2, height: 14).offset(x: rest - 1) }
                    Circle().fill(.white).frame(width: knob, height: knob)
                        .shadow(color: .black.opacity(0.35), radius: 4, y: 1)
                        .scaleEffect(dragging ? 1.15 : 1)
                        .offset(x: at - knob / 2)
                }
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .simultaneousGesture(DragGesture(minimumDistance: 3)
                    .updating($across) { drag, across, _ in
                        if across == nil { across = abs(drag.translation.width) >= abs(drag.translation.height) }
                    }
                    .onChanged { drag in
                        guard enabled, dragging else { return }
                        let raw = range.lowerBound + (range.upperBound - range.lowerBound) * min(max((drag.location.x - knob / 2) / room, 0), 1)
                        value = abs(part(raw) - part(home)) < 0.025 ? home : (raw / step).rounded() * step
                    })
            }
            .frame(height: 36)
        }
        .onChange(of: dragging) { if !dragging { done() } }
        .animation(.easeOut(duration: 0.12), value: dragging)
        .sensoryFeedback(.impact(weight: .light), trigger: value == home) { _, now in now && dragging }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(name)
        .accessibilityValue(shown)
        .accessibilityAdjustableAction { way in
            let by = max(step, (range.upperBound - range.lowerBound) / 20)
            value = min(max(value + (way == .increment ? by : -by), range.lowerBound), range.upperBound)
            done()
        }
    }
}
