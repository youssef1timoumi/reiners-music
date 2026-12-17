import Foundation
import LinkCore
import Security

/// The computer's code, kept in the Keychain.
enum Keychain {
    private static var item: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "ytm-rs link",
            kSecAttrAccount as String: "computer",
        ]
    }

    static func load() -> PairLink? {
        var query = item
        query[kSecReturnData as String] = true
        var found: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &found) == errSecSuccess, let data = found as? Data else { return nil }
        return try? JSONDecoder().decode(PairLink.self, from: data)
    }

    static func save(_ link: PairLink?) {
        SecItemDelete(item as CFDictionary)
        guard let link, let data = try? JSONEncoder().encode(link) else { return }
        var new = item
        new[kSecValueData as String] = data
        // Readable with the phone locked, once it's been unlocked: music goes on then.
        new[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(new as CFDictionary, nil)
    }
}
