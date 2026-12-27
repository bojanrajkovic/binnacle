import Foundation

/// The kind of object an owner's row opens into. Workloads, Services, and Nodes open their Pods.
/// CronJobs open their Jobs.
public enum ChildKind: Sendable, Hashable {
    case pods
    case jobs

    /// Creates the kind that Return opens on a row of `type`, or returns nil when Return opens
    /// Describe. A Service row whose Selector column reads `<none>` opens Describe.
    public init?(of type: ResourceType, row: ResourceTable.Row, in table: ResourceTable) {
        if type.isCronJob {
            self = .jobs
        } else if type.selectsPods || type.isNode {
            self = .pods
        } else if type.isService {
            let selector = table.index(ofColumn: "Selector").flatMap { row.cells[safe: $0]?.text }
            guard selector != "<none>" else { return nil }
            self = .pods
        } else {
            return nil
        }
    }

    /// Finds the children's type among the types the cluster serves, or returns nil when the
    /// cluster doesn't serve it.
    public func type(in types: [ResourceType]) -> ResourceType? {
        switch self {
        case .pods: types.first(where: \.isPod)
        case .jobs: types.first { $0.group == "batch" && $0.kind == "Job" }
        }
    }
}

/// The objects that belong to one owner, such as a Deployment's Pods or a CronJob's Jobs, and
/// how to list them.
public struct ChildList: Hashable, Sendable {
    /// How the list finds the owner's objects.
    public enum Match: Hashable, Sendable {
        /// A label selector that the server applies, built from the owner's `spec.selector`.
        case labels(String)
        /// A field selector that the server applies, such as `spec.nodeName=ip-10-0-1-42`.
        case fields(String)
        /// The objects whose `ownerReferences` include this UID. The server can't filter on
        /// owners, so `contains` filters the rows after the list arrives.
        case owner(uid: String)
        /// Every object that a release installs. ``ClusterClient/contents(of:types:known:)`` finds them.
        case release
    }

    public let type: ResourceType
    /// The namespace to list. Nil lists every namespace.
    public let namespace: String?
    public let match: Match

    public init(type: ResourceType, namespace: String?, match: Match) {
        self.type = type
        self.namespace = namespace
        self.match = match
    }

    /// Builds the list request for an owner's children: a Node's pods by `spec.nodeName`, a
    /// CronJob's Jobs by owner UID, and the pods of a workload or Service by its selector. Returns
    /// nil when the owner has no selector or UID, or when the cluster doesn't serve the children's
    /// type.
    public init?(of owner: ObjectRef, object: JSONValue, kind: ChildKind, types: [ResourceType]) {
        guard let type = kind.type(in: types) else { return nil }
        if owner.type.isNode {
            self.init(type: type, namespace: nil, match: .fields("spec.nodeName=\(owner.name)"))
        } else if kind == .jobs {
            guard let uid = object.metadata.uid.string else { return nil }
            self.init(type: type, namespace: owner.namespace, match: .owner(uid: uid))
        } else {
            guard let selector = podSelector(for: object) else { return nil }
            self.init(type: type, namespace: owner.namespace, match: .labels(selector))
        }
    }

    public var labelSelector: String? {
        if case .labels(let selector) = match { selector } else { nil }
    }

    public var fieldSelector: String? {
        if case .fields(let selector) = match { selector } else { nil }
    }

    /// Whether a listed row belongs to the owner. Only an owner match filters rows here; the
    /// server has already applied the selectors.
    public func contains(_ row: ResourceTable.Row) -> Bool {
        if case .owner(let uid) = match { row.owners.contains { $0.uid == uid } } else { true }
    }
}
