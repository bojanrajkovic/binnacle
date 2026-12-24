import Foundation
import KubeKit

/// Identifies this Mac's items in iCloud Keychain. macOS reads the ID from the hardware, so it
/// differs on a new Mac that Migration Assistant set up from this one. Empty on iOS, which only
/// reads the items.
let thisMac: String = {
    #if os(macOS)
    var id = UUID_NULL
    var wait = timespec()
    withUnsafeMutablePointer(to: &id) { $0.withMemoryRebound(to: UInt8.self, capacity: 16) { _ = gethostuuid($0, &wait) } }
    return UUID(uuid: id).uuidString
    #else
    return ""
    #endif
}()

/// The items that a Mac must save and remove so that its items in iCloud Keychain match the wanted
/// contexts.
struct SyncChanges: Equatable {
    var save: [SyncedContext]
    var remove: [SyncedContext]

    /// Compares `wanted` with the stored items that `mac` wrote. Ignores items from other Macs.
    init(stored: [SyncedContext], wanted: [SyncedContext], mac: String) {
        let own = stored.filter { $0.mac == mac }
        let names = Set(wanted.map(\.context.name))
        save = wanted.filter { !own.contains($0) }
        remove = own.filter { !names.contains($0.context.name) }
    }
}

/// The contexts in an iPhone's or iPad's Keychain.
public struct DeviceContexts: Equatable, Sendable {
    /// Every context the app shows, sorted by name.
    let all: [StoredContext]
    /// The contexts in `all` that came from a Mac.
    let synced: [SyncedContext]

    /// Combines the imported and synced contexts. If an imported context and a synced context have
    /// the same name, the app uses the imported one. If two Macs sync contexts with the same name,
    /// the app uses the context from the Mac whose ID sorts first.
    public init(imported: [StoredContext], synced: [SyncedContext]) {
        var seen = Set(imported.map(\.name))
        self.synced = synced.sorted { $0.mac < $1.mac }.filter { seen.insert($0.context.name).inserted }
        all = (imported + self.synced.map(\.context)).sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// Returns the names of the contexts that were added, removed, or replaced since `old`.
    func changes(since old: DeviceContexts?) -> Set<String> {
        let before = Dictionary(uniqueKeysWithValues: (old?.all ?? []).map { ($0.name, $0) })
        let after = Dictionary(uniqueKeysWithValues: all.map { ($0.name, $0) })
        return Set(before.keys).union(after.keys).filter { before[$0] != after[$0] }
    }
}
