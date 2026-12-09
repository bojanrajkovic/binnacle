import KubeKit

/// One step away from a type's full table: a Deployment opened to show its pods, for example. A
/// window has a stack of them, because a CronJob opens its Jobs and a Job opens its pods. Leaving
/// a scope restores the table it replaced.
public struct Scope: Equatable, Sendable {
    /// The row the scope was entered from, such as the Deployment whose pods it lists.
    public let origin: ObjectRef
    public let children: ChildList
    /// Set when a reload finds that the origin was deleted. The table stays on screen until the
    /// user leaves the scope, so the last pods remain visible.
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
