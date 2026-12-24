import Foundation
import Security

/// Stores the iPhone app's contexts in the Keychain, one item per context.
///
/// The items can be read only while the device is unlocked, and they never leave it: iOS keeps them
/// out of iCloud Keychain and out of a restore to another device. The items remain in the
/// Keychain after the user deletes the app.
public struct ContextStore: Sendable {
    private let items = KeychainItems(service: "com.coderinserepeat.binnacle.contexts", isSynced: false)

    public init() {}

    /// Returns every stored context.
    public func contexts() throws -> [StoredContext] {
        try items.all().map { StoredContext(name: $0.name, document: $0.document) }
    }

    /// Stores a context. If a context with the same name exists, this replaces it.
    public func save(_ context: StoredContext) throws {
        try items.save(context.document, name: context.name)
    }

    public func remove(_ name: String) throws {
        try items.remove(name)
    }
}

/// A Keychain error.
public struct ContextStoreError: Error, LocalizedError, Equatable {
    public let status: OSStatus

    public var errorDescription: String? {
        if status == errSecMissingEntitlement { return "This build of Binnacle isn't signed to use the Keychain." }
        let reason = SecCopyErrorMessageString(status, nil) as String? ?? "unknown error"
        return "The Keychain returned an error: \(reason) (\(status))."
    }
}
