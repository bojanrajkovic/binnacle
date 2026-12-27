import KubeKit

/// A narrowed table that the user entered from a row, such as a Deployment's pods after Return, or
/// a pod's ReplicaSet after ⇧J. A window has a stack of scopes, because a CronJob opens its Jobs
/// and a Job opens its pods. Leaving a scope restores the table it replaced.
public struct Scope: Equatable, Sendable {
    /// How the user entered a scope.
    public enum Entry: Equatable, Sendable {
        /// The user pressed Return on the origin, and the scope lists what the origin owns.
        case children
        /// The user pressed ⇧J on the origin, and the scope shows the origin's owner.
        case owner(OwnerReference)
        /// The user pressed Return on a managed release, and the scope lists the release's objects.
        case release(Release)
    }

    /// The row that the user entered the scope from, such as the Deployment whose pods the scope
    /// lists.
    public let origin: ObjectRef
    public let entry: Entry
    public let children: ChildList
    /// Set when a reload finds that the origin was deleted. The table stays on screen until the
    /// user leaves the scope, so the last pods remain visible. Only a `.children` scope checks for a
    /// deleted origin, because in a jump scope the owner's deletion already empties the table.
    public internal(set) var originDeleted = false
    /// The table this scope replaced.
    let parent: TableState

    /// The type of the table this scope replaced, such as Deployments.
    public var parentType: ResourceType { parent.type }
}

/// The table settings that the user chose: selection, filter, label chips, and sort. Leaving a
/// scope restores them.
struct TableState: Equatable, Sendable {
    let type: ResourceType
    let selection: ResourceTable.Row.ID?
    let filterText: String
    let labelChips: [LabelChip]
    let sort: TableSort?
}
