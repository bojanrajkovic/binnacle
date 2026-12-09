import Foundation

/// Names one object: its type, its namespace when the type has one, and its name.
public struct ObjectRef: Hashable, Sendable {
    public let type: ResourceType
    public let namespace: String?
    public let name: String

    public init(type: ResourceType, namespace: String?, name: String) {
        self.type = type
        self.namespace = type.namespaced ? namespace : nil
        self.name = name
    }

    /// `kind/name`, as kubectl prints it.
    public var title: String { "\(type.kind.lowercased())/\(name)" }

    public var path: String { type.path(namespace: namespace, name: name) }
}

/// What Binnacle needs to know about a pod to read its logs or forward a port to it.
public struct PodInfo: Hashable, Sendable, Identifiable {
    public struct Port: Hashable, Sendable {
        public let name: String?
        public let number: Int
        public let container: String

        public init(name: String?, number: Int, container: String) {
            self.name = name
            self.number = number
            self.container = container
        }
    }

    public let name: String
    public let namespace: String
    /// Container names in spec order, init containers last.
    public let containers: [String]
    /// TCP ports the containers declare.
    public let ports: [Port]
    public let ready: Bool

    public var id: String { "\(namespace)/\(name)" }

    public init(name: String, namespace: String, containers: [String], ports: [Port], ready: Bool) {
        self.name = name
        self.namespace = namespace
        self.containers = containers
        self.ports = ports
        self.ready = ready
    }

    public init(object: JSONValue) {
        name = object.metadata.name.string ?? ""
        namespace = object.metadata.namespace.string ?? "default"
        let main = object.spec.containers.array
        containers = (main + object.spec.initContainers.array).compactMap(\.name.string)
        ports = main.flatMap { container in
            container.ports.array
                .filter { ($0["protocol"].string ?? "TCP") == "TCP" }
                .compactMap { port in
                    port.containerPort.int.map { Port(name: port.name.string, number: $0, container: container.name.string ?? "") }
                }
        }
        ready = object.status.phase.string == "Running"
            && object.status.conditions.array.contains { $0.type.string == "Ready" && $0.status.string == "True" }
    }
}

/// The label selector that finds a workload's pods, built from `spec.selector`.
/// Nil when the object has no selector, such as a Service without one.
public func podSelector(for object: JSONValue) -> String? {
    // Services put labels directly in spec.selector. Workloads nest labels under matchLabels and
    // expressions under matchExpressions.
    let selector = object.spec.selector
    let labels = selector.matchLabels.members.isEmpty ? selector.members.filter { $0.value.string != nil } : selector.matchLabels.members
    let terms = labels.sorted { $0.key < $1.key }.compactMap { key, value in value.string.map { "\(key)=\($0)" } }
        + selector.matchExpressions.array.compactMap(selectorTerm)
    return terms.isEmpty ? nil : terms.joined(separator: ",")
}

/// Writes one `matchExpressions` entry in label selector syntax, such as `env in (prod,staging)`.
private func selectorTerm(_ expression: JSONValue) -> String? {
    guard let key = expression.key.string else { return nil }
    let values = expression.values.array.compactMap(\.string).joined(separator: ",")
    return switch expression["operator"].string {
    case "In": "\(key) in (\(values))"
    case "NotIn": "\(key) notin (\(values))"
    case "Exists": key
    case "DoesNotExist": "!\(key)"
    default: nil
    }
}

/// The Describe tab's content: the facts about an object a person checks first.
public struct ObjectDescription: Sendable, Equatable {
    public struct Section: Sendable, Equatable, Identifiable {
        public let title: String
        public let rows: [Row]
        public var id: String { title }
    }

    public struct Row: Sendable, Equatable, Identifiable {
        public let label: String
        public let value: String
        public var id: String { label }
    }

    public let sections: [Section]

    public init(object: JSONValue) {
        var sections: [Section] = []
        let metadata = object.metadata

        let overview = [
            Row(label: "Name", value: metadata.name.string ?? ""),
            Row(label: "Namespace", value: metadata.namespace.string ?? ""),
            Row(label: "Created", value: metadata.creationTimestamp.string ?? ""),
            Row(label: "Owner", value: metadata.ownerReferences.array.map { "\($0.kind.string ?? "")/\($0.name.string ?? "")" }.joined(separator: ", ")),
        ]
        sections.append(Section(title: "Overview", rows: overview.filter { !$0.value.isEmpty }))

        // Most kinds keep their useful details in the top-level scalar fields of spec and status, so
        // the Describe tab lists those fields in their own sections.
        for (title, value) in [("Spec", object.spec), ("Status", object.status)] {
            let rows = value.members.sorted { $0.key < $1.key }.compactMap { key, member -> Row? in
                switch member {
                case .string, .number, .bool: Row(label: key, value: member.summary)
                default: nil
                }
            }
            if !rows.isEmpty { sections.append(Section(title: title, rows: rows)) }
        }

        func pairs(_ title: String, _ value: JSONValue) {
            let rows = value.members.sorted { $0.key < $1.key }.map { Row(label: $0.key, value: $0.value.summary) }
            if !rows.isEmpty { sections.append(Section(title: title, rows: rows)) }
        }
        pairs("Labels", metadata.labels)
        pairs("Annotations", metadata.annotations)

        let conditions = object.status.conditions.array.map { condition in
            let detail = [condition.status.string, condition.reason.string, condition.message.string].compactMap(\.self).filter { !$0.isEmpty }
            return Row(label: condition.type.string ?? "", value: detail.joined(separator: " · "))
        }
        if !conditions.isEmpty { sections.append(Section(title: "Conditions", rows: conditions)) }

        // Pods carry containers in spec. Workloads carry them in the pod template.
        let podSpec = object.spec.containers.array.isEmpty ? object.spec.template.spec : object.spec
        let statuses = Dictionary(object.status.containerStatuses.array.compactMap { status in status.name.string.map { ($0, status) } }) { first, _ in first }
        let containers = podSpec.containers.array.map { container in
            let name = container.name.string ?? ""
            var parts = [container.image.string ?? ""]
            if let status = statuses[name] {
                let state = status.state.members.first
                let reason = state?.value.reason.string
                parts.append([state?.key, reason].compactMap(\.self).joined(separator: ": "))
                parts.append("\(status.restartCount.int ?? 0) restarts")
            }
            return Row(label: name, value: parts.filter { !$0.isEmpty }.joined(separator: " · "))
        }
        if !containers.isEmpty { sections.append(Section(title: "Containers", rows: containers)) }

        self.sections = sections
    }
}

/// Removes `metadata.managedFields` from an object's YAML, as kubectl does. The block records
/// which controller set each field and is several times longer than the object.
public func strippingManagedFields(fromYAML yaml: String) -> String {
    var output: [Substring] = []
    var skipping = false
    for line in yaml.split(separator: "\n", omittingEmptySubsequences: false) {
        if skipping {
            // The block ends at the next key indented as deep as `managedFields:` itself.
            let ends = line.hasPrefix("  ") && !line.hasPrefix("   ") && !line.hasPrefix("  -")
            if ends || !line.hasPrefix(" ") { skipping = false } else { continue }
        }
        if line == "  managedFields:" {
            skipping = true
            continue
        }
        output.append(line)
    }
    return output.joined(separator: "\n")
}
