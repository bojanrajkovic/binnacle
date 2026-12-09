import Foundation

/// One entry in an object's `metadata.ownerReferences`: an object that owns it, such as a pod's
/// ReplicaSet or a Job's CronJob.
public struct OwnerReference: Hashable, Sendable, Decodable {
    /// The owner's group and version, such as `apps/v1`, or `v1` for the core group.
    public let apiVersion: String
    public let kind: String
    public let name: String
    public let uid: String
    /// True for the owner that manages the object. At most one of an object's owners is its
    /// controller.
    public let controller: Bool

    public init(apiVersion: String, kind: String, name: String, uid: String, controller: Bool) {
        self.apiVersion = apiVersion
        self.kind = kind
        self.name = name
        self.uid = uid
        self.controller = controller
    }

    enum CodingKeys: CodingKey { case apiVersion, kind, name, uid, controller }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        apiVersion = try container.decode(String.self, forKey: .apiVersion)
        kind = try container.decode(String.self, forKey: .kind)
        name = try container.decode(String.self, forKey: .name)
        uid = try container.decode(String.self, forKey: .uid)
        controller = try container.decodeIfPresent(Bool.self, forKey: .controller) ?? false
    }

    /// `Kind/name`, the form that the palette's `owner` command accepts.
    public var commandName: String { "\(kind)/\(name)" }

    /// The API group, or the empty string for the core group.
    public var group: String {
        guard let slash = apiVersion.firstIndex(of: "/") else { return "" }
        return String(apiVersion[..<slash])
    }

    /// Finds the owner's type in `types`, or returns nil when the cluster doesn't serve it. It
    /// compares group and kind and ignores the version. Discovery lists each type at a single
    /// version, and a reference can name an older version, such as `apps/v1beta2`.
    public func type(in types: [ResourceType]) -> ResourceType? {
        types.first { $0.group == group && $0.kind == kind }
    }
}

extension ResourceTable.Row {
    /// The owner that manages the object: the one marked as its controller, or the only owner when
    /// none is marked. It's nil when the object has no owners, or has several and none is the
    /// controller.
    public var primaryOwner: OwnerReference? {
        owners.first(where: \.controller) ?? (owners.count == 1 ? owners.first : nil)
    }
}
