import Foundation
import Security

/// Stores the iPhone app's contexts in the Keychain, one item per context.
///
/// The items can be read only while the device is unlocked, and they never leave it: iOS keeps them
/// out of iCloud Keychain and out of a restore to another device. The items remain in the
/// Keychain after the user deletes the app.
public struct ContextStore: Sendable {
    private let service: String

    public init(service: String = "com.coderinserepeat.binnacle.contexts") {
        self.service = service
    }

    /// Returns every stored context, sorted by name.
    public func contexts() throws -> [StoredContext] {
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
            return StoredContext(name: name, document: document)
        }
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// Stores a context, and replaces the one with the same name.
    public func save(_ context: StoredContext) throws {
        var query = baseQuery
        query[kSecAttrAccount] = context.name
        let values: [CFString: Any] = [
            kSecValueData: context.document,
            kSecAttrAccessible: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
        ]
        let status = SecItemUpdate(query as CFDictionary, values as CFDictionary)
        guard status == errSecItemNotFound else { return try check(status) }
        try check(SecItemAdd(query.merging(values) { _, new in new } as CFDictionary, nil))
    }

    public func remove(_ name: String) throws {
        var query = baseQuery
        query[kSecAttrAccount] = name
        let status = SecItemDelete(query as CFDictionary)
        if status != errSecItemNotFound { try check(status) }
    }

    private var baseQuery: [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecUseDataProtectionKeychain: true]
    }

    private func check(_ status: OSStatus) throws {
        guard status == errSecSuccess else { throw ContextStoreError(status: status) }
    }
}

/// A Keychain error.
public struct ContextStoreError: Error, LocalizedError, Equatable {
    public let status: OSStatus

    public var errorDescription: String? {
        let reason = SecCopyErrorMessageString(status, nil) as String? ?? "unknown error"
        return "The Keychain returned an error: \(reason) (\(status))."
    }
}
