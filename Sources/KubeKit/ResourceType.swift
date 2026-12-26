import Foundation

/// A kind of object the API server serves, such as pods or a custom resource.
public struct ResourceType: Identifiable, Hashable, Sendable {
    /// The API group. The core group is the empty string.
    public let group: String
    public let version: String
    /// The plural name used in API paths, such as `deployments`.
    public let resource: String
    public let kind: String
    public let namespaced: Bool
    public let shortNames: [String]
    public let verbs: Set<String>
    /// True when the server offers a `scale` subresource for the type.
    public let scalable: Bool

    public var id: String { group.isEmpty ? resource : "\(resource).\(group)" }

    public init(
        group: String, version: String, resource: String, kind: String, namespaced: Bool,
        shortNames: [String] = [], verbs: Set<String> = ["get", "list", "watch", "delete", "update"], scalable: Bool = false
    ) {
        self.group = group
        self.version = version
        self.resource = resource
        self.kind = kind
        self.namespaced = namespaced
        self.shortNames = shortNames
        self.verbs = verbs
        self.scalable = scalable
    }

    /// The name shown in the sidebar: the kind split into words and made plural, such as "Stateful Sets".
    public var title: String {
        var words: [String] = []
        for character in kind {
            if character.isUppercase, let last = words.last, last.last?.isLowercase == true {
                words.append(String(character))
            } else if words.isEmpty {
                words.append(String(character))
            } else {
                words[words.count - 1].append(character)
            }
        }
        guard let last = words.popLast() else { return resource }
        let plural: String
        if ["ss", "us", "x", "ch"].contains(where: last.hasSuffix) {
            plural = last + "es"
        } else if last.hasSuffix("s") {
            // Already plural, as in Endpoints.
            plural = last
        } else if last.hasSuffix("y"), let before = last.dropLast().last, !"aeiou".contains(before) {
            plural = last.dropLast() + "ies"
        } else {
            plural = last + "s"
        }
        return (words + [plural]).joined(separator: " ")
    }

    /// The API path of the collection, one object, or one of its subresources.
    /// A nil namespace on a namespaced type means every namespace.
    public func path(namespace: String?, name: String? = nil, subresource: String? = nil) -> String {
        var path = group.isEmpty ? "/api/\(version)" : "/apis/\(group)/\(version)"
        if namespaced, let namespace { path += "/namespaces/\(namespace)" }
        path += "/\(resource)"
        if let name { path += "/\(name)" }
        if let subresource { path += "/\(subresource)" }
        return path
    }

    public var canDelete: Bool { verbs.contains("delete") }
    public var canUpdate: Bool { verbs.contains("update") }
    /// Restarting patches the pod template, which only these kinds have.
    public var canRestart: Bool { group == "apps" && ["Deployment", "StatefulSet", "DaemonSet"].contains(kind) && verbs.contains("patch") }
    public var isPod: Bool { group.isEmpty && kind == "Pod" }
    public var isService: Bool { group.isEmpty && kind == "Service" }
    public var isNode: Bool { group.isEmpty && kind == "Node" }
    public var isCronJob: Bool { group == "batch" && kind == "CronJob" }
    /// Kinds whose pods are found through `spec.selector`.
    public var selectsPods: Bool {
        (group == "apps" && ["Deployment", "StatefulSet", "DaemonSet", "ReplicaSet"].contains(kind)) || (group == "batch" && kind == "Job")
    }
    public var hasLogs: Bool { isPod || selectsPods }
    public var canForward: Bool { isPod || isService }
}

/// One group-version's entry from API discovery, reduced to the fields Binnacle reads.
public struct DiscoveredResource: Sendable, Equatable {
    public let name: String
    public let kind: String
    public let namespaced: Bool
    public let shortNames: [String]
    public let verbs: [String]

    public init(name: String, kind: String, namespaced: Bool, shortNames: [String] = [], verbs: [String]) {
        self.name = name
        self.kind = kind
        self.namespaced = namespaced
        self.shortNames = shortNames
        self.verbs = verbs
    }
}

extension ResourceType {
    /// Builds the list of types from discovery output.
    ///
    /// Types that can't be listed are dropped, since a table needs a list. When a group serves a
    /// resource in several versions, the first version in `groupVersions` is kept: discovery returns
    /// a group's preferred version first.
    public static func catalog(from groupVersions: [(groupVersion: String, resources: [DiscoveredResource])]) -> [ResourceType] {
        var seen = Set<String>()
        var types: [ResourceType] = []
        for (groupVersion, resources) in groupVersions {
            let parts = groupVersion.split(separator: "/", maxSplits: 1).map(String.init)
            let (group, version) = parts.count == 2 ? (parts[0], parts[1]) : ("", parts.first ?? "v1")
            let scalable = Set(resources.filter { $0.name.hasSuffix("/scale") }.map { String($0.name.dropLast("/scale".count)) })
            for resource in resources where !resource.name.contains("/") && resource.verbs.contains("list") {
                let type = ResourceType(
                    group: group, version: version, resource: resource.name, kind: resource.kind, namespaced: resource.namespaced,
                    shortNames: resource.shortNames, verbs: Set(resource.verbs), scalable: scalable.contains(resource.name))
                if seen.insert(type.id).inserted { types.append(type) }
            }
        }
        return types
    }
}

/// A sidebar section: one API group and its types.
public struct ResourceGroup: Identifiable, Hashable, Sendable {
    public let name: String
    public let types: [ResourceType]
    public var id: String { name }

    public init(name: String, types: [ResourceType]) {
        self.name = name
        self.types = types
    }

    /// Groups types by API group for the sidebar: core first, then the built-in groups, then
    /// custom resource groups, each in alphabetical order. It leaves out the metrics group, because
    /// the usage columns on Pods and Nodes already show that group's data.
    public static func sections(for types: [ResourceType]) -> [ResourceGroup] {
        let byGroup = Dictionary(grouping: types.filter { $0.group != Metrics.group }, by: \.group)
        func isBuiltIn(_ group: String) -> Bool { !group.contains(".") || group.hasSuffix(".k8s.io") }
        let names = byGroup.keys.sorted { left, right in
            let rank = { (group: String) in group.isEmpty ? 0 : isBuiltIn(group) ? 1 : 2 }
            return (rank(left), left) < (rank(right), right)
        }
        return names.map { name in
            ResourceGroup(name: name.isEmpty ? "core" : name, types: (byGroup[name] ?? []).sorted { $0.title < $1.title })
        }
    }
}
