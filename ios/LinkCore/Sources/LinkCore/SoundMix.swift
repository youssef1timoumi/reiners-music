import Foundation

/// How songs sound: speed, reverb and bass together. The desktop app's `Vibe`, and `Mix` in
/// its `jam.rs`, on the same scales: a mix sounds alike on both.
public struct SoundMix: Codable, Equatable, Sendable {
    public enum Room: String, Codable, CaseIterable, Sendable { case room, hall, bigHall = "big_hall" }

    /// 1 is the song's own.
    public var speed: Double
    /// Off: slower is deeper, like a record.
    public var keepPitch: Bool
    /// 0 to 100.
    public var reverb: Int
    public var room: Room
    /// 0 to 100.
    public var bass: Int

    public static let speeds = 0.5 ... 2.0
    public static let original = SoundMix()

    public init(speed: Double = 1, keepPitch: Bool = false, reverb: Int = 0, room: Room = .hall, bass: Int = 0) {
        self.speed = speed.isFinite ? (min(max(speed, Self.speeds.lowerBound), Self.speeds.upperBound) * 1000).rounded() / 1000 : 1
        self.keepPitch = keepPitch
        self.reverb = min(max(reverb, 0), 100)
        self.room = room
        self.bass = min(max(bass, 0), 100)
    }

    enum CodingKeys: String, CodingKey { case speed, keepPitch = "keep_pitch", reverb, room, bass }

    /// Someone else may have written it: kept to what a player does.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func small(_ key: CodingKeys) throws -> Int { Int(min(max(try c.decodeIfPresent(Double.self, forKey: key) ?? 0, 0), 100)) }
        self.init(speed: try c.decodeIfPresent(Double.self, forKey: .speed) ?? 1, keepPitch: try c.decodeIfPresent(Bool.self, forKey: .keepPitch) ?? false,
                  reverb: try small(.reverb), room: (try c.decodeIfPresent(String.self, forKey: .room)).flatMap(Room.init) ?? .hall, bass: try small(.bass))
    }

    /// Whether it leaves songs as they are.
    public var isOriginal: Bool { abs(speed - 1) < 0.004 && reverb == 0 && bass == 0 }

    /// The same to the ear: a room or a pitch that does nothing doesn't count.
    public func sounds(like o: SoundMix) -> Bool {
        abs(speed - o.speed) < 0.004 && reverb == o.reverb && bass == o.bass && (reverb == 0 || room == o.room) && (abs(speed - 1) < 0.004 || keepPitch == o.keepPitch)
    }

    /// How much of what's heard is the room, 0 to 1. The desktop app turns the song down by a
    /// quarter as it turns the room up to 0.6; a system reverb is told only how the two share.
    public var wet: Double {
        let amount = Double(reverb) / 100, room = 0.6 * amount
        return room / (room + 1 - 0.25 * amount)
    }

    /// The amount that gives this share: for a setting from before the scales were one.
    public static func reverb(wet: Double) -> Int {
        let share = min(max(wet, 0), 0.99), ratio = share / (1 - share)
        return Int((min(ratio / (0.6 + 0.25 * ratio), 1) * 100).rounded())
    }

    public var bassDB: Double { Double(bass) / 10 }

    /// "0.85× · Reverb 55% · Bass +30%"
    public var about: String {
        [abs(speed - 1) < 0.004 ? nil : String(format: "%.2f×", speed), reverb == 0 ? nil : "Reverb \(reverb)%", bass == 0 ? nil : "Bass +\(bass)%"].compactMap { $0 }.joined(separator: " · ")
    }
}
