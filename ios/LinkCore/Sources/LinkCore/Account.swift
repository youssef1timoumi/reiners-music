import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Signed in with Google to a Reiner's Music server: the account's devices see each other.
/// See `accounts.rs` in the desktop app.

/// Another device of the account (or this one: `me`).
public struct AccountDevice: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var name: String
    /// "iphone", "windows", "macos", "linux"…
    public var kind: String
    public var me: Bool
    public var online: Bool
    public var now: DeviceNow?
}

/// What a device says it plays.
public struct DeviceNow: Codable, Hashable, Sendable {
    public var id: String?
    public var title: String?
    public var artist: String?
    public var playing: Bool?
    public var position_ms: Double?

    public init(id: String? = nil, title: String? = nil, artist: String? = nil, playing: Bool? = nil, position_ms: Double? = nil) {
        self.id = id
        self.title = title
        self.artist = artist
        self.playing = playing
        self.position_ms = position_ms
    }
}

public struct AccountDevices: Codable, Sendable {
    public var email: String
    public var name: String
    public var devices: [AccountDevice]
}

/// A command another device sent this one: as a linked computer's, or music to play.
public struct DeviceCommand: Codable, Sendable, Equatable {
    public var cmd: String
    public var value: Double?
    public var songs: [Song]?
    public var index: Int?
    public var position_ms: Double?

    public init(cmd: String, value: Double? = nil, songs: [Song]? = nil, index: Int? = nil, position_ms: Double? = nil) {
        self.cmd = cmd
        self.value = value
        self.songs = songs
        self.index = index
        self.position_ms = position_ms
    }

    /// The music handed over: these songs, from `index`, `at` seconds in.
    public static func play(_ songs: [Song], index: Int, at seconds: Double) -> Self {
        Self(cmd: "play", songs: songs, index: index, position_ms: (seconds * 1000).rounded())
    }
}

public struct Delivered: Codable, Sendable {
    public var from: String
    public var cmd: DeviceCommand
}

/// What a server says about signing in to it.
public struct AccountConfig: Codable, Sendable {
    public var google: Bool
    public var ios_client_id: String?
}

public struct SignedIn: Codable, Sendable {
    public var key: String
    public var device: String
    public var email: String
    public var name: String?
}

public enum AccountError: LocalizedError, Equatable {
    case badServer, notAServer, noGoogle, refused(String)

    public var errorDescription: String? {
        switch self {
        case .badServer: "That server address doesn't look right."
        case .notAServer: "That address isn't a Reiner's Music server."
        case .noGoogle: "That server doesn't offer signing in with Google. Scan its code instead."
        case .refused(let why): why
        }
    }
}

public enum Account {
    /// A server address as typed: `https://` added when left out, no slash at the end.
    /// HTTPS only: the device key must never cross in the clear.
    public static func normalize(_ text: String) -> String? {
        var s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        while s.hasSuffix("/") { s.removeLast() }
        if !s.contains("://") { s = "https://" + s }
        guard let url = URLComponents(string: s), url.scheme == "https", let host = url.host, !host.isEmpty,
              url.query == nil, url.fragment == nil, url.user == nil else { return nil }
        return s
    }

    /// The pairing link a sign-in makes: the server, with this device's own key.
    public static func link(base: String, key: String) -> PairLink? {
        var q = URLComponents()
        q.queryItems = [URLQueryItem(name: "url", value: base), URLQueryItem(name: "token", value: key), URLQueryItem(name: "server", value: "1")]
        let query = q.percentEncodedQuery?.replacingOccurrences(of: ":", with: "%3A").replacingOccurrences(of: "/", with: "%2F") ?? ""
        return PairLink("reinersmusic://pair?\(query)")
    }

    /// Google's redirect for an iOS client: its ID turned around, as Google gives it.
    public static func redirectScheme(clientID: String) -> String {
        "com.googleusercontent.apps." + clientID.replacingOccurrences(of: ".apps.googleusercontent.com", with: "")
    }

    public static func config(base: String) async throws -> AccountConfig {
        guard let url = URL(string: base + "/v1/account/config") else { throw AccountError.badServer }
        let (data, response) = try await URLSession.shared.data(for: URLRequest(url: url, timeoutInterval: 15))
        guard (response as? HTTPURLResponse)?.statusCode == 200, let config = try? JSONDecoder().decode(AccountConfig.self, from: data) else {
            throw AccountError.notAServer
        }
        return config
    }

    /// The code Google gave back, traded by the server: this iPhone's key.
    public static func signIn(base: String, code: String, verifier: String, redirect: String, deviceName: String) async throws -> SignedIn {
        guard let url = URL(string: base + "/v1/account/google") else { throw AccountError.badServer }
        var request = URLRequest(url: url, timeoutInterval: 30)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode([
            "code": code, "code_verifier": verifier, "redirect_uri": redirect, "client": "ios",
            "device_name": deviceName, "device_kind": "iphone",
        ])
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            struct Why: Decodable { var error: String }
            throw AccountError.refused((try? JSONDecoder().decode(Why.self, from: data))?.error ?? "The server turned that sign-in down.")
        }
        let signed = try JSONDecoder().decode(SignedIn.self, from: data)
        guard signed.key.count == 64, signed.key.allSatisfy({ $0.isHexDigit }) else { throw AccountError.refused("The server sent no key.") }
        return signed
    }
}
