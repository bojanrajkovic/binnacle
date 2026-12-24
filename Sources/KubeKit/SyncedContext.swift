import Foundation

/// A context that a Mac syncs to the user's iPhone and iPad through iCloud Keychain.
public struct SyncedContext: Codable, Sendable, Equatable {
    /// The ID of the Mac that wrote the item. Two Macs can sync contexts with the same name, and
    /// each Mac changes only its own items.
    public let mac: String
    public let context: StoredContext
    /// Whether the user marked the context read-only on the Mac.
    public let isReadOnly: Bool

    public init(mac: String, context: StoredContext, isReadOnly: Bool) {
        self.mac = mac
        self.context = context
        self.isReadOnly = isReadOnly
    }
}

/// Stores the synced contexts in iCloud Keychain, one item per Mac and context.
///
/// On the Mac, the app must be signed with a provisioning profile. Without a profile, every method
/// throws a ``ContextStoreError``.
public struct SyncedContextStore: Sendable {
    private let items = KeychainItems(service: "com.coderinserepeat.binnacle.synced", isSynced: true)

    public init() {}

    /// Returns the contexts from every Mac. This skips an item that it can't decode, because a newer
    /// version of the Mac app could have written it.
    public func contexts() throws -> [SyncedContext] {
        try items.all().compactMap { try? JSONDecoder().decode(SyncedContext.self, from: $0.document) }
    }

    public func save(_ synced: SyncedContext) throws {
        try items.save(JSONEncoder().encode(synced), name: name(synced))
    }

    public func remove(_ synced: SyncedContext) throws {
        try items.remove(name(synced))
    }

    private func name(_ synced: SyncedContext) -> String { "\(synced.mac)/\(synced.context.name)" }
}
