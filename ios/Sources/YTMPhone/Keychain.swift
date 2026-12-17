import Foundation
import LinkCore
import Security

/// The computer's code, and a server's, kept in the Keychain.
enum Keychain {
    enum Slot: String { case computer, server }

    private static func item(_ slot: Slot) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "reiners-music link",
            kSecAttrAccount as String: slot.rawValue,
        ]
    }

    static func load(_ slot: Slot = .computer) -> PairLink? {
        var query = item(slot)
        query[kSecReturnData as String] = true
        var found: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &found) == errSecSuccess, let data = found as? Data else { return nil }
        return try? JSONDecoder().decode(PairLink.self, from: data)
    }

    static func save(_ link: PairLink?, as slot: Slot = .computer) {
        SecItemDelete(item(slot) as CFDictionary)
        guard let link, let data = try? JSONEncoder().encode(link) else { return }
        var new = item(slot)
        new[kSecValueData as String] = data
        // Readable with the phone locked, once it's been unlocked: music goes on then.
        new[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(new as CFDictionary, nil)
    }
}
