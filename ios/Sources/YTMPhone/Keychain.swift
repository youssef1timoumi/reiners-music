import Foundation
import LinkCore
import Security

/// The computers' codes, and a server's, kept in the Keychain.
enum Keychain {
    /// `computer`: the only one there was, in versions before several could be linked.
    enum Slot: String { case computer, computers, server }

    private static func item(_ slot: Slot) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "reiners-music link",
            kSecAttrAccount as String: slot.rawValue,
        ]
    }

    static func load<T: Decodable>(_ slot: Slot, as type: T.Type = T.self) -> T? {
        var query = item(slot)
        query[kSecReturnData as String] = true
        var found: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &found) == errSecSuccess, let data = found as? Data else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    static func computers() -> LinkedComputers {
        if let kept: LinkedComputers = load(.computers) { return kept }
        var all = LinkedComputers()
        if let only: PairLink = load(.computer) {
            _ = all.add(only)
            if save(all, as: .computers) { save(nil as PairLink?, as: .computer) }
        }
        return all
    }

    @discardableResult
    static func save(_ value: (some Encodable)?, as slot: Slot) -> Bool {
        SecItemDelete(item(slot) as CFDictionary)
        guard let value, let data = try? JSONEncoder().encode(value) else { return false }
        var new = item(slot)
        new[kSecValueData as String] = data
        // Readable with the phone locked, once it's been unlocked: music goes on then.
        new[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(new as CFDictionary, nil) == errSecSuccess
    }
}
