import KubeKit

/// One step into an owner, such as a Deployment opened to show its pods. A window keeps a stack
/// of them, because a CronJob opens its Jobs and a Job opens its pods. Leaving a scope puts back
/// the table it replaced.
public struct Scope: Equatable, Sendable {
    public let owner: ObjectRef
    public let children: ChildList
    /// Set when a reload finds that the owner was deleted. The table stays, so its last pods can
    /// still be read, until the user leaves.
    public internal(set) var ownerDeleted = false
    /// The table this scope replaced.
    let parent: TableState

    /// The type of the table this scope replaced, such as Deployments.
    public var parentType: ResourceType { parent.type }
}

/// The parts of a table the user chose, so that leaving a scope can restore them.
struct TableState: Equatable, Sendable {
    let type: ResourceType
    let selection: ResourceTable.Row.ID?
    let filterText: String
    let labelChips: [LabelChip]
    let sort: TableSort?
}
