import Foundation
import Security

/// Reads, saves, and removes the Keychain items of one service. Each item has a name and contains a
/// document.
struct KeychainItems: Sendable {
    let service: String
    /// Whether iCloud Keychain copies the items to the user's other devices.
    let isSynced: Bool

    func all() throws -> [(name: String, document: Data)] {
        var query = baseQuery
        query[kSecMatchLimit] = kSecMatchLimitAll
        query[kSecReturnAttributes] = true
        query[kSecReturnData] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return [] }
        try check(status)
        return (result as? [[CFString: Any]] ?? []).compactMap { item in
            guard let name = item[kSecAttrAccount] as? String, let document = item[kSecValueData] as? Data else { return nil }
            return (name, document)
        }
    }

    /// Stores a document. If an item with the same name exists, this replaces its document.
    func save(_ document: Data, name: String) throws {
        var query = baseQuery
        query[kSecAttrAccount] = name
        let values: [CFString: Any] = [
            kSecValueData: document,
            // iCloud Keychain doesn't sync an item that's limited to this device.
            kSecAttrAccessible: isSynced ? kSecAttrAccessibleWhenUnlocked : kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
        ]
        let status = SecItemUpdate(query as CFDictionary, values as CFDictionary)
        guard status == errSecItemNotFound else { return try check(status) }
        try check(SecItemAdd(query.merging(values) { _, new in new } as CFDictionary, nil))
    }

    func remove(_ name: String) throws {
        var query = baseQuery
        query[kSecAttrAccount] = name
        let status = SecItemDelete(query as CFDictionary)
        if status != errSecItemNotFound { try check(status) }
    }

    private var baseQuery: [CFString: Any] {
        [
            kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrSynchronizable: isSynced,
            kSecUseDataProtectionKeychain: true,
        ]
    }

    private func check(_ status: OSStatus) throws {
        guard status == errSecSuccess else { throw ContextStoreError(status: status) }
    }
}
