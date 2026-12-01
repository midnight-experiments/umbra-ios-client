// The wallet's secret (its mnemonic, or a Zswap seed in hex) in this device's Keychain: the one place the app keeps it.
// Stored when a wallet is opened, readable only while the device is unlocked, never synchronized to another device or
// put in a backup that leaves it (`kSecAttrAccessibleWhenUnlockedThisDeviceOnly`, not synchronizable); read at launch,
// so the wallet opens with no words typed; deleted by Remove key. Nothing of the secret is logged or written elsewhere.

import Foundation
import Security

enum KeyStore {
    private static let base: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "local.umbradb.pir-wallet",
        kSecAttrAccount as String: "wallet-secret",
        kSecAttrSynchronizable as String: kCFBooleanFalse as Any,
    ]

    struct Failure: Error, CustomStringConvertible {
        let description: String
    }

    /// Keeps `secret`, in place of any secret kept before.
    static func save(_ secret: String) throws {
        SecItemDelete(base as CFDictionary)
        var item = base
        item[kSecValueData as String] = Data(secret.utf8)
        item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        let status = SecItemAdd(item as CFDictionary, nil)
        guard status == errSecSuccess else { throw Failure(description: "the Keychain did not keep the key (status \(status))") }
    }

    /// The secret kept; nil when there is none.
    static func load() throws -> String? {
        var query = base
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &out)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = out as? Data, let secret = String(data: data, encoding: .utf8) else {
            throw Failure(description: "the Keychain did not give the key (status \(status))")
        }
        return secret
    }

    /// Deletes the secret kept, if any.
    static func delete() throws {
        let status = SecItemDelete(base as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw Failure(description: "the Keychain did not delete the key (status \(status))")
        }
    }
}
