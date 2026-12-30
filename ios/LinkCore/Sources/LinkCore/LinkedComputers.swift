import Foundation

/// A computer this iPhone is linked with.
public struct LinkedComputer: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public internal(set) var link: PairLink
    /// Its name as it last gave it, for when it's off.
    public internal(set) var name: String?

    /// Its name on the network, from its code.
    var host: String? { link.hosts.first { $0.hasSuffix(".local") }.map { String($0.dropLast(6)).lowercased() } }
    public var shownName: String { name ?? host ?? "Computer" }
}

/// The computers this iPhone is linked with, and which one it uses.
public struct LinkedComputers: Codable, Equatable, Sendable {
    public private(set) var all: [LinkedComputer] = []
    private var used: UUID?

    public init() {}

    public var current: LinkedComputer? { all.first { $0.id == used } ?? all.first }

    public subscript(id: UUID) -> LinkedComputer? { all.first { $0.id == id } }

    /// A code just scanned. One linked already, by its code or its name on the network,
    /// keeps its place and takes the new code.
    public mutating func add(_ link: PairLink) -> (computer: LinkedComputer, new: Bool) {
        let new = LinkedComputer(id: UUID(), link: link)
        if let i = all.firstIndex(where: { $0.link.token == link.token || ($0.host != nil && $0.host == new.host) }) {
            all[i].link = link
            return (all[i], false)
        }
        all.append(new)
        if all.count == 1 { used = new.id }
        return (new, true)
    }

    public mutating func use(_ id: UUID) {
        if self[id] != nil { used = id }
    }

    /// With the one in use gone, the first of the others is used.
    public mutating func remove(_ id: UUID) {
        let next = current?.id == id ? all.first { $0.id != id }?.id : current?.id
        all.removeAll { $0.id == id }
        used = next
    }

    /// False when that's what it was called already.
    public mutating func name(_ id: UUID, _ name: String) -> Bool {
        guard !name.isEmpty, let i = all.firstIndex(where: { $0.id == id }), all[i].name != name else { return false }
        all[i].name = name
        return true
    }
}
