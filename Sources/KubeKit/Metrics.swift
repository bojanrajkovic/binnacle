import Foundation

/// Parses Kubernetes resource quantities, such as `250m` CPU or `512Mi` of memory.
public enum Quantity {
    private static let suffixes: [(suffix: String, factor: Double)] = [
        ("Ki", 0x1p10), ("Mi", 0x1p20), ("Gi", 0x1p30), ("Ti", 0x1p40), ("Pi", 0x1p50), ("Ei", 0x1p60),
        ("n", 1e-9), ("u", 1e-6), ("m", 1e-3), ("k", 1e3), ("M", 1e6), ("G", 1e9), ("T", 1e12), ("P", 1e15), ("E", 1e18),
    ]

    /// Converts a quantity to its base unit: cores for CPU, bytes for memory. Returns nil when
    /// the text isn't a quantity.
    public static func parse(_ text: String) -> Double? {
        let (number, factor) = suffixes.first { text.hasSuffix($0.suffix) }
            .map { (String(text.dropLast($0.suffix.count)), $0.factor) } ?? (text, 1)
        // A bare exponent such as `1e3` is a quantity too, and `Double` reads it.
        guard let value = Double(number), value.isFinite else { return nil }
        return value * factor
    }
}

/// An amount of CPU, in cores, and of memory, in bytes. Either can be missing, as when a pod sets
/// no memory limit.
public struct ComputeAmounts: Sendable, Hashable {
    public var cpu: Double?
    public var memory: Double?

    public init(cpu: Double? = nil, memory: Double? = nil) {
        self.cpu = cpu
        self.memory = memory
    }

    /// Reads a `{"cpu": "250m", "memory": "64Mi"}` map.
    init(_ map: [String: String]?) {
        self.init(cpu: map?["cpu"].flatMap(Quantity.parse), memory: map?["memory"].flatMap(Quantity.parse))
    }
}

/// What an object is allowed to use, read from the object in a table row.
public enum Allotment: Sendable, Hashable {
    /// A pod's requests and limits, summed over its app and sidecar containers. A pod has a limit
    /// only when every one of them sets one, because a container without a limit can use the whole
    /// node. Init containers that run before the pod starts are left out: they've finished by the
    /// time the pod has usage to compare.
    case pod(requests: ComputeAmounts, limits: ComputeAmounts)
    /// A node's allocatable CPU and memory.
    case node(allocatable: ComputeAmounts)

    static func pod(containers: [(requests: ComputeAmounts, limits: ComputeAmounts)]) -> Allotment {
        func total(_ values: [Double?]) -> Double? {
            values.contains(nil) ? nil : sum(values)
        }
        return .pod(
            requests: ComputeAmounts(cpu: sum(containers.map(\.requests.cpu)), memory: sum(containers.map(\.requests.memory))),
            limits: ComputeAmounts(cpu: total(containers.map(\.limits.cpu)), memory: total(containers.map(\.limits.memory))))
    }
}

/// Adds the values that are present, or returns nil when none is.
private func sum(_ values: [Double?]) -> Double? {
    let present = values.compactMap(\.self)
    return present.isEmpty ? nil : present.reduce(0, +)
}

/// The two kinds the metrics API measures.
public enum MeteredKind: Sendable, Hashable {
    case pod
    case node

    public init?(_ type: ResourceType) {
        guard type.group.isEmpty else { return nil }
        switch type.kind {
        case "Pod": self = .pod
        case "Node": self = .node
        default: return nil
        }
    }

    /// The metrics API's resource name.
    public var resource: String {
        switch self {
        case .pod: "pods"
        case .node: "nodes"
        }
    }
}

/// Reads the `metrics.k8s.io` API, which metrics-server serves.
public enum Metrics {
    public static let group = "metrics.k8s.io"

    /// Returns the API path that lists a kind's usage. A nil namespace lists every namespace.
    public static func path(for kind: MeteredKind, namespace: String?) -> String {
        let scope = kind == .pod ? namespace.map { "namespaces/\($0)/" } ?? "" : ""
        return "/apis/\(group)/v1beta1/\(scope)\(kind.resource)"
    }

    /// Decodes a `PodMetricsList` or `NodeMetricsList` into usage keyed by `namespace/name`, the
    /// same key as ``ResourceTable/Row/metricsKey``. A pod's usage is the sum of its containers'
    /// usage, and is nil for a resource that no container reports.
    public static func usage(json: Data) throws -> [String: ComputeAmounts] {
        let list = try JSONDecoder().decode(Wire.self, from: json)
        var usage: [String: ComputeAmounts] = [:]
        for item in list.items {
            let amounts = item.usage.map(ComputeAmounts.init) ?? item.containers.map { containers in
                let parts = containers.map { ComputeAmounts($0.usage) }
                return ComputeAmounts(cpu: sum(parts.map(\.cpu)), memory: sum(parts.map(\.memory)))
            } ?? ComputeAmounts()
            usage[ResourceTable.Row.metricsKey(namespace: item.metadata.namespace, name: item.metadata.name)] = amounts
        }
        return usage
    }

    private struct Wire: Decodable {
        struct Item: Decodable {
            struct Metadata: Decodable {
                let name: String
                let namespace: String?
            }
            struct Container: Decodable {
                let usage: [String: String]
            }
            let metadata: Metadata
            /// A node's usage.
            let usage: [String: String]?
            /// A pod's usage, per container.
            let containers: [Container]?
        }
        let items: [Item]
    }
}

extension ResourceTable.Row {
    /// The row's key in the usage map, `namespace/name`. Nodes have an empty namespace.
    public var metricsKey: String { Self.metricsKey(namespace: namespace, name: name) }

    static func metricsKey(namespace: String?, name: String) -> String {
        "\(namespace ?? "")/\(name)"
    }
}

extension ResourceTable {
    /// Returns the table with usage columns before Age, the way k9s shows them.
    ///
    /// For Pods it adds CPU and MEM, and each as a percentage of the pod's requests and limits. For
    /// Nodes it adds CPU and MEM, and each as a percentage of the node's allocatable resources. A
    /// usage cell is empty when the row has no metrics yet. A percentage cell is also empty when
    /// there's no request, limit, or allocatable value to divide by.
    ///
    /// `%CPU/R` and `%MEM/R` are wide columns, which start hidden, so the Pods table fits a window
    /// about 1,000 points across. `%CPU/L` and `%MEM/L` show by default, because Kubernetes
    /// throttles a pod at its CPU limit and kills it at its memory limit.
    public func adding(usage: [String: ComputeAmounts], for kind: MeteredKind) -> ResourceTable {
        let names = switch kind {
        case .pod: ["CPU", "MEM", "%CPU/R", "%CPU/L", "%MEM/R", "%MEM/L"]
        case .node: ["CPU", "MEM", "%CPU", "%MEM"]
        }
        let position = index(ofColumn: "Age") ?? columns.count

        var merged = self
        merged.columns.insert(contentsOf: names.map { Column(name: $0, priority: $0.hasSuffix("/R") ? 1 : 0) }, at: position)
        merged.rows = rows.map { row in
            var cells = row.cells
            cells.insert(contentsOf: Self.usageCells(usage[row.metricsKey], allotment: row.allotment, kind: kind), at: position)
            return Row(id: row.id, name: row.name, namespace: row.namespace, created: row.created, owners: row.owners, cells: cells, allotment: row.allotment)
        }
        return merged
    }

    private static func usageCells(_ used: ComputeAmounts?, allotment: Allotment?, kind: MeteredKind) -> [Cell] {
        let percentages: [(Double?, Double?)] = switch (kind, allotment) {
        case (.pod, .pod(let requests, let limits)?):
            [(used?.cpu, requests.cpu), (used?.cpu, limits.cpu), (used?.memory, requests.memory), (used?.memory, limits.memory)]
        case (.node, .node(let allocatable)?):
            [(used?.cpu, allocatable.cpu), (used?.memory, allocatable.memory)]
        case (.pod, _):
            Array(repeating: (nil, nil), count: 4)
        case (.node, _):
            Array(repeating: (nil, nil), count: 2)
        }
        return [cpu(used?.cpu), memory(used?.memory)] + percentages.map(percentage)
    }

    private static func cpu(_ cores: Double?) -> Cell {
        guard let cores else { return .empty }
        let millicores = (cores * 1000).rounded()
        return .measured(millicores, "\(Int(millicores))m")
    }

    private static func memory(_ bytes: Double?) -> Cell {
        guard let bytes else { return .empty }
        let mebibytes = (bytes / 0x1p20).rounded()
        return .measured(mebibytes, "\(Int(mebibytes))Mi")
    }

    private static func percentage(_ pair: (used: Double?, of: Double?)) -> Cell {
        guard let used = pair.used, let whole = pair.of, whole > 0 else { return .empty }
        let percent = (used / whole * 100).rounded()
        return .measured(percent, "\(Int(percent))%")
    }
}
