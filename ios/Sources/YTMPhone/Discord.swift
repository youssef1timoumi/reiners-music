import LinkCore
import SwiftUI

// Play on Discord: Reiner's AI, a Discord bot, plays a playlist in a voice channel. The
// iPhone lists the channels and controls what plays straight with the bot; the songs
// themselves are sent by Reiner's Music on the server or the computer, which go on with it
// once this app is closed.

extension Color {
    /// Discord's own blue, for what's about Discord.
    static let discord = Color(red: 0.345, green: 0.396, blue: 0.949)
}

struct DiscordGuild: Decodable, Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    var icon: String?
    /// The one voice channel the key is for, when it's for one.
    var only: String?
}

struct DiscordChannel: Decodable, Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    var category: String?
    var members: Int
}

/// A playlist the bot plays, as it says.
struct DiscordPlaying: Decodable, Identifiable, Equatable, Sendable {
    let id: String
    let guild: String
    let channel: String
    let name: String
    let title: String
    var song: String?
    var paused: Bool
    var have: Int
    var count: Int
    var sent: Bool
    /// 0 to 1. An older bot has none.
    var volume: Double?
}

/// A channel's name without the emoji and dots servers put in front ("🔊・General").
func plainChannel(_ name: String) -> String {
    let plain = name.drop { !$0.isLetter && !$0.isNumber }
    return plain.isEmpty ? name : String(plain)
}

@MainActor
final class DiscordModel: ObservableObject {
    /// Never saved, as on the computer: it's gone when the app is.
    @Published private(set) var key: String?
    @Published private(set) var guilds: [DiscordGuild]?
    @Published private(set) var channels: [String: [DiscordChannel]] = [:]
    @Published private(set) var playing: [DiscordPlaying] = []
    /// The channel a playlist is on its way to.
    @Published private(set) var starting: String?
    @Published var problem: String?
    @Published private(set) var checking = false
    /// The key sheet is up (see `asksDiscordKey`).
    @Published var askingKey = false

    /// The bot's bridge, behind the music server.
    private static let bridge = (Account.normalize("reinersbot.space/music") ?? "https://reinersbot.space/music") + "/discord"

    static func isKey(_ text: String) -> Bool {
        text.count == 64 && text.allSatisfy(\.isHexDigit)
    }

    /// Tries `typed`: kept (till the app closes) if the bot knows it.
    func use(_ typed: String) async {
        let typed = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.isKey(typed) else {
            problem = "That isn't a key from Reiner's AI. A key is 64 letters and digits."
            return
        }
        checking = true
        defer { checking = false }
        do {
            let found: [DiscordGuild] = try await ask("GET", "/v1/guilds", key: typed)
            key = typed
            guilds = found
            channels = [:]
            problem = nil
            await refresh()
            for guild in found { await loadChannels(guild) }
        } catch is CancellationError {
        } catch {
            problem = error.localizedDescription
        }
    }

    func forget() {
        key = nil
        guilds = nil
        channels = [:]
        playing = []
        problem = nil
    }

    func loadChannels(_ guild: DiscordGuild) async {
        guard let key else { return }
        do {
            let all: [DiscordChannel] = try await ask("GET", "/v1/guilds/\(guild.id)/voice", key: key)
            channels[guild.id] = all.filter { guild.only == nil || $0.id == guild.only }
        } catch is CancellationError {
        } catch {
            problem = error.localizedDescription
        }
    }

    /// What the bot plays for this key now.
    func refresh() async {
        guard let key else { return }
        if let now: [DiscordPlaying] = try? await ask("GET", "/v1/playing", key: key), now != playing {
            playing = now
        }
    }

    func command(_ list: DiscordPlaying, _ what: String) async {
        guard let key else { return }
        let ok: [String: Bool]? = try? await ask("POST", "/v1/playing/\(list.id)/\(what)", key: key)
        if ok == nil {
            problem = "Reiner's AI didn't answer. Try again."
        } else {
            problem = nil
            // Stopped: gone from here at once, whatever the next look says.
            if what == "stop" { playing.removeAll { $0.id == list.id } }
        }
        try? await Task.sleep(for: .milliseconds(600))
        await refresh()
    }

    /// Turns a playlist up or down for everyone in the channel, 0 to 1.
    func setVolume(_ level: Double, of id: String) async {
        guard let key else { return }
        let _: [String: Bool]? = try? await ask("POST", "/v1/playing/\(id)/volume/\(Int((level * 100).rounded()))", key: key)
        if let i = playing.firstIndex(where: { $0.id == id }) { playing[i].volume = level }
    }

    /// Sends `songs` to `channel`, through the computer when it's there (it's signed in to
    /// YouTube), else the server. True once the bot plays the first song.
    func play(_ songs: [Song], title: String, in channel: DiscordChannel, of guild: DiscordGuild, through model: AppModel) async -> Bool {
        guard let key, !songs.isEmpty, starting == nil else { return false }
        starting = channel.id
        defer { starting = nil }
        problem = nil
        let name = "\(plainChannel(channel.name)) · \(guild.name)"
        let sent = Array(songs.prefix(1000))
        var through: [PCClient] = []
        if model.connected, let computer = model.computer { through.append(computer) }
        if let server = model.server { through.append(server) }
        if !model.connected, let computer = model.computer { through.append(computer) }
        guard !through.isEmpty else {
            problem = "Play on Discord needs Reiner's Music open on your computer, or your server."
            return false
        }
        var used: PCClient?
        for from in through {
            do {
                try await from.discordPlay(key: key, guild: guild.id, channel: channel.id, name: name, title: title, songs: sent)
                used = from
                break
            } catch LinkError.notFound {
                continue
            } catch LinkError.refused(let why) where why.contains("no such") {
                continue
            } catch {
                problem = error.localizedDescription
                return false
            }
        }
        guard let used else {
            problem = "Can't reach your computer or your server."
            return false
        }
        // Till the bot plays a song, or what sends them says what went wrong.
        for _ in 0..<45 {
            try? await Task.sleep(for: .seconds(1))
            await refresh()
            if playing.contains(where: { $0.channel == channel.id && $0.song != nil }) { return true }
            if let said = try? await used.discordStatus(key: key) {
                if let why = said.error {
                    problem = why
                    return false
                }
                if !said.sending, !playing.contains(where: { $0.channel == channel.id }) {
                    problem = "The songs didn't get to Discord. Try again."
                    return false
                }
            }
        }
        return true
    }

    private struct Refusal: LocalizedError {
        var errorDescription: String?
    }

    private struct Why: Decodable {
        var error: String
    }

    private func ask<T: Decodable>(_ method: String, _ path: String, key: String) async throws -> T {
        guard let url = URL(string: Self.bridge + path) else { throw Refusal(errorDescription: "Reiner's AI can't be reached.") }
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.httpMethod = method
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: request)
        } catch let error as URLError where error.code == .cancelled {
            // Asked by a screen that's gone (a row scrolled away): not a failure.
            throw CancellationError()
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw Refusal(errorDescription: "Reiner's AI can't be reached. Check your connection.")
        }
        switch (response as? HTTPURLResponse)?.statusCode {
        case 200:
            return try JSONDecoder().decode(T.self, from: data)
        case 401:
            if self.key == key { forget() }
            throw Refusal(errorDescription: "Reiner's AI doesn't know that key, or it ran out. Type /music in Discord for a new one.")
        case 429:
            throw Refusal(errorDescription: "Slow down a little, then try again.")
        default:
            let why = (try? JSONDecoder().decode(Why.self, from: data))?.error
            throw Refusal(errorDescription: why.map { $0.hasSuffix(".") ? $0 : $0 + "." } ?? "Reiner's AI isn't taking music right now.")
        }
    }
}

