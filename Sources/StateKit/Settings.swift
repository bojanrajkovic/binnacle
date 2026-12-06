import Foundation
import Observation

/// Preferences that outlive a launch, kept in `UserDefaults`.
@Observable @MainActor
public final class Settings {
    private let defaults: UserDefaults

    /// Contexts where Binnacle refuses to delete, restart, or scale.
    public var readOnlyContexts: Set<String> {
        didSet { defaults.set(readOnlyContexts.sorted(), forKey: Key.readOnly) }
    }

    /// Resource type IDs shown at the top of the sidebar, in order.
    public var pinnedTypes: [String] {
        didSet { defaults.set(pinnedTypes, forKey: Key.pinned) }
    }

    /// The context the last window used, so a new window opens on it.
    public var lastContext: String? {
        didSet { defaults.set(lastContext, forKey: Key.lastContext) }
    }

    public static let defaultPins = ["pods", "deployments.apps", "services", "events"]

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        readOnlyContexts = Set(defaults.stringArray(forKey: Key.readOnly) ?? [])
        pinnedTypes = defaults.stringArray(forKey: Key.pinned) ?? Self.defaultPins
        lastContext = defaults.string(forKey: Key.lastContext)
    }

    public func isReadOnly(_ context: String) -> Bool {
        readOnlyContexts.contains(context)
    }

    public func setReadOnly(_ readOnly: Bool, context: String) {
        if readOnly { readOnlyContexts.insert(context) } else { readOnlyContexts.remove(context) }
    }

    public func togglePin(_ typeID: String) {
        if let index = pinnedTypes.firstIndex(of: typeID) {
            pinnedTypes.remove(at: index)
        } else {
            pinnedTypes.append(typeID)
        }
    }

    private enum Key {
        static let readOnly = "readOnlyContexts"
        static let pinned = "pinnedTypes"
        static let lastContext = "lastContext"
    }
}
