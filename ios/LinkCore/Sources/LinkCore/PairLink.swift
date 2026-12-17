import Foundation

/// What the QR code on the computer says: `reinersmusic://pair?host=a,b&port=…&token=…`,
/// and a server's (`reiners-music --serve add-key`) with `&server=1`.
public struct PairLink: Codable, Equatable, Sendable {
    public var hosts: [String]
    public var port: Int
    public var token: String
    /// A server's: it searches and gives songs, and plays nothing. Absent in links kept
    /// before there were servers.
    public var server: Bool?

    public var isServer: Bool { server == true }

    /// Nil for anything but a code for a computer on the home network: a web page can
    /// open such a link too, and mustn't point the app at a server of its own.
    public init?(_ text: String) {
        guard let parts = URLComponents(string: text), parts.scheme == "reinersmusic", parts.host == "pair" else { return nil }
        func value(_ name: String) -> String? { parts.queryItems?.first { $0.name == name }?.value }
        let hosts = (value("host") ?? "").split(separator: ",").map(String.init).filter(Self.isLocal)
        guard !hosts.isEmpty,
              let port = value("port").flatMap(Int.init), (1...65535).contains(port),
              let token = value("token"), token.count == 64, token.allSatisfy(\.isHexDigit)
        else { return nil }
        self.hosts = hosts
        self.port = port
        self.token = token
        self.server = value("server") == "1" ? true : nil
    }

    static func isLocal(_ host: String) -> Bool {
        if host.hasSuffix(".local") {
            return host.dropLast(6).allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") } && host.count > 6
        }
        let parts = host.split(separator: ".", omittingEmptySubsequences: false).map { UInt8($0) }
        guard parts.count == 4, let a = parts[0], let b = parts[1], parts[2] != nil, parts[3] != nil else { return false }
        // The last, Tailscale's: they reach the computer from anywhere.
        return a == 10 || a == 127 || (a == 192 && b == 168) || (a == 172 && (16...31).contains(b))
            || (a == 100 && (64...127).contains(b))
    }
}
