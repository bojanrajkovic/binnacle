import Foundation
import Synchronization

/// A cluster of invented data: a `payments` namespace with one crash-looping pod.
///
/// Screenshots and docs use it so they never show a real cluster, and model tests use it so they
/// run without a network. A delete removes the object from later tables. An update changes
/// only the YAML that ``yaml(_:)`` returns. Restart and scale succeed and change nothing.
public struct DemoCluster: ClusterClient {
    public let context: ContextInfo
    /// Names of the objects deleted through this client. It's a class so that copies of the
    /// client share one set.
    private final class Deleted: Sendable {
        let names = Mutex<Set<String>>([])
    }
    private let deleted = Deleted()
    /// The YAML of each object updated through this client. It's a class so that copies of the
    /// client share the YAML.
    private final class Updated: Sendable {
        let yaml = Mutex<[ObjectRef: String]>([:])
    }
    private let updated = Updated()

    public init(context: ContextInfo = ContextInfo(name: "prod-us-east", cluster: "prod-us-east", user: "sre", namespace: "payments")) {
        self.context = context
    }

    public static let contexts = [
        ContextInfo(name: "prod-us-east", cluster: "prod-us-east", user: "sre", namespace: "payments"),
        ContextInfo(name: "staging", cluster: "staging", user: "sre", namespace: "payments"),
        ContextInfo(name: "kind-local", cluster: "kind-local", user: "kind-local", namespace: nil),
    ]

    public static let types: [ResourceType] = [
        ResourceType(group: "", version: "v1", resource: "pods", kind: "Pod", namespaced: true, shortNames: ["po"], verbs: ["get", "list", "watch", "delete", "patch", "update"]),
        ResourceType(group: "", version: "v1", resource: "services", kind: "Service", namespaced: true, shortNames: ["svc"], verbs: ["get", "list", "watch", "delete", "patch", "update"]),
        ResourceType(group: "", version: "v1", resource: "configmaps", kind: "ConfigMap", namespaced: true, shortNames: ["cm"]),
        ResourceType(group: "", version: "v1", resource: "secrets", kind: "Secret", namespaced: true),
        ResourceType(group: "", version: "v1", resource: "events", kind: "Event", namespaced: true, shortNames: ["ev"]),
        ResourceType(group: "", version: "v1", resource: "namespaces", kind: "Namespace", namespaced: false, shortNames: ["ns"]),
        ResourceType(group: "", version: "v1", resource: "nodes", kind: "Node", namespaced: false, shortNames: ["no"]),
        ResourceType(group: "apps", version: "v1", resource: "deployments", kind: "Deployment", namespaced: true, shortNames: ["deploy"], verbs: ["get", "list", "watch", "delete", "patch", "update"], scalable: true),
        ResourceType(group: "apps", version: "v1", resource: "replicasets", kind: "ReplicaSet", namespaced: true, shortNames: ["rs"], verbs: ["get", "list", "watch", "delete", "patch", "update"], scalable: true),
        ResourceType(group: "apps", version: "v1", resource: "statefulsets", kind: "StatefulSet", namespaced: true, shortNames: ["sts"], verbs: ["get", "list", "watch", "delete", "patch", "update"], scalable: true),
        ResourceType(group: "apps", version: "v1", resource: "daemonsets", kind: "DaemonSet", namespaced: true, shortNames: ["ds"], verbs: ["get", "list", "watch", "delete", "patch", "update"]),
        ResourceType(group: "batch", version: "v1", resource: "jobs", kind: "Job", namespaced: true),
        ResourceType(group: "batch", version: "v1", resource: "cronjobs", kind: "CronJob", namespaced: true, shortNames: ["cj"]),
        ResourceType(group: "networking.k8s.io", version: "v1", resource: "ingresses", kind: "Ingress", namespaced: true, shortNames: ["ing"]),
        ResourceType(group: "networking.k8s.io", version: "v1", resource: "networkpolicies", kind: "NetworkPolicy", namespaced: true, shortNames: ["netpol"]),
        ResourceType(group: "cert-manager.io", version: "v1", resource: "certificates", kind: "Certificate", namespaced: true, shortNames: ["cert"]),
        ResourceType(group: "cert-manager.io", version: "v1", resource: "issuers", kind: "Issuer", namespaced: true),
        ResourceType(group: "apiextensions.k8s.io", version: "v1", resource: "customresourcedefinitions", kind: "CustomResourceDefinition", namespaced: false, shortNames: ["crd"]),
        ResourceType(group: "helm.toolkit.fluxcd.io", version: "v2", resource: "helmreleases", kind: "HelmRelease", namespaced: true, shortNames: ["hr"]),
        ResourceType(group: "argoproj.io", version: "v1alpha1", resource: "applications", kind: "Application", namespaced: true, shortNames: ["app"]),
        ResourceType(group: "metrics.k8s.io", version: "v1beta1", resource: "nodes", kind: "NodeMetrics", namespaced: false, verbs: ["get", "list"]),
        ResourceType(group: "metrics.k8s.io", version: "v1beta1", resource: "pods", kind: "PodMetrics", namespaced: true, verbs: ["get", "list"]),
    ]

    /// The pod the screenshots select.
    public static let failingPod = "checkout-api-7d9f8b6c4-q4tjr"

    public func serverVersion() async throws -> String { "v1.33.2" }
    public func resourceTypes() async throws -> [ResourceType] { Self.types }
    public func namespaces() async throws -> [String] { ["default", "ingress", "kube-system", "observability", "payments"] }

    public func table(_ type: ResourceType, namespace: String?, labelSelector: String?, fieldSelector: String?) async throws -> ResourceTable {
        let (columns, listed) = Self.tables[type.resource] ?? (["Name", "Age"], [])
        let deleted = deleted.names.withLock(\.self)
        // The demo objects are labeled app=<name without its suffix>, so an app requirement keeps
        // the rows whose names start with its value. On Secrets, a `name` requirement keeps one
        // release's Helm records. Other requirements match every row.
        let release = (labelSelector ?? "").split(separator: ",").first { type.kind == "Secret" && $0.hasPrefix("name=") }?.dropFirst(5)
        let apps = (labelSelector ?? "").split(separator: ",").compactMap { requirement in
            requirement.hasPrefix("app=") ? "\(requirement.dropFirst(4))-" : nil
        }
        // A spec.nodeName requirement keeps the pods whose Node cell matches the node's name, and a
        // metadata.name requirement keeps the row with that name.
        let fields = (fieldSelector ?? "").split(separator: ",")
        func field(_ name: String) -> String? { fields.first { $0.hasPrefix("\(name)=") }.map { String($0.dropFirst(name.count + 1)) } }
        let node = field("spec.nodeName"), name = field("metadata.name")
        let nodeColumn = columns.firstIndex(of: "Node")
        let rows = listed.filter { cells in
            !deleted.contains(cells[0]) && apps.allSatisfy { cells[0].hasPrefix($0) }
                && (node == nil || nodeColumn.map { cells[$0] == node } == true)
                && (name == nil || cells[0] == name)
                && (release.map { cells[0].hasPrefix("sh.helm.release.v1.\($0).v") } ?? true)
        }
        return ResourceTable(
            columns: columns.map { ResourceTable.Column(name: $0, priority: Self.wideColumns[type.resource]?.contains($0) == true ? 1 : 0) },
            rows: rows.map { cells in
                // The ID comes from the object's name, like a UID, so it stays the same when
                // other rows are added or removed.
                ResourceTable.Row(
                    id: "\(type.resource)/\(cells[0])", name: cells[0], namespace: type.namespaced ? "payments" : nil,
                    created: Self.created(age: cells.last ?? ""),
                    owners: Self.owners(of: cells[0], kind: type.kind),
                    cells: cells.map { cell in Double(cell).map(ResourceTable.Cell.number) ?? .text(cell) },
                    allotment: MeteredKind(type).flatMap { Self.allotment(of: cells[0], kind: $0) },
                    tags: Self.releaseTags["\(type.resource)/\(cells[0])"] ?? [:])
            })
    }

    public func usage(of kind: MeteredKind, namespace: String?) async throws -> [String: ComputeAmounts] {
        var usage: [String: ComputeAmounts] = [:]
        for (name, used) in Self.used where (kind == .node) == name.hasPrefix("ip-") {
            usage[ResourceTable.Row.metricsKey(namespace: kind == .pod ? "payments" : nil, name: name)] = Self.amounts(used.cpu, used.memory)
        }
        return usage
    }

    public func changes(_ type: ResourceType, namespace: String?, labelSelector: String?) -> AsyncStream<Void> {
        AsyncStream { $0.finish() }
    }

    public func object(_ ref: ObjectRef) async throws -> JSONValue {
        try checkExists(ref)
        if ref.type.kind == "Secret", let record = try Self.record(named: ref.name) { return record }
        if ref.type.kind == "Application" { return Self.application(named: ref.name) }
        return try JSONValue(json: Data(Self.objectJSON(name: ref.name, kind: ref.type.kind).utf8))
    }

    private func checkExists(_ ref: ObjectRef) throws {
        if deleted.names.withLock({ $0.contains(ref.name) }) {
            throw TransportError.status(404, message: "\(ref.type.resource) \"\(ref.name)\" not found")
        }
    }

    public func yaml(_ ref: ObjectRef) async throws -> String {
        try checkExists(ref)
        return updated.yaml.withLock { $0[ref] } ?? Self.yaml.replacingOccurrences(of: "NAME", with: ref.name).replacingOccurrences(of: "KIND", with: ref.type.kind)
    }

    public func update(_ ref: ObjectRef, yaml: String, dryRun: Bool) async throws -> String {
        let current = try resourceVersion(inYAML: try await self.yaml(ref)).flatMap(Int.init) ?? 0
        let sent = try resourceVersion(inYAML: yaml)
        guard sent == nil || sent == String(current) else {
            throw TransportError.status(409, message: "Operation cannot be fulfilled on \(ref.type.resource) \"\(ref.name)\": the object has been modified")
        }
        guard !dryRun else { return yaml }
        let saved = replacingResourceVersion(inYAML: yaml, with: String(current + 1)) ?? yaml
        updated.yaml.withLock { $0[ref] = saved }
        return saved
    }

    public func events(for ref: ObjectRef) async throws -> ResourceTable {
        ResourceTable(
            columns: ["Last Seen", "Type", "Reason", "Object", "Message"].map { ResourceTable.Column(name: $0) },
            rows: [
                ["41m", "Normal", "Scheduled", "Successfully assigned payments/\(ref.name) to ip-10-0-2-8"],
                ["40m", "Normal", "Pulled", "Container image \"registry.example.com/checkout-api:4f1c2ab\" already present on machine"],
                ["2m", "Warning", "BackOff", "Back-off restarting failed container api in pod \(ref.name)"],
            ].enumerated().map { index, cells in
                ResourceTable.Row(
                    id: "event-\(index)", name: cells[2], namespace: "payments", created: nil, owners: [],
                    cells: [cells[0], cells[1], cells[2], ref.title, cells[3]].map(ResourceTable.Cell.text))
            })
    }

    public func pods(for ref: ObjectRef) async throws -> [PodInfo] {
        let names = ref.type.isPod ? [ref.name] : (Self.tables["pods"]?.rows ?? []).map { $0[0] }.filter { $0.hasPrefix(ref.name) }
        return names.map { name in
            PodInfo(
                name: name, namespace: "payments", containers: ["api", "envoy"],
                ports: [.init(name: "http", number: 8080, container: "api"), .init(name: "admin", number: 9901, container: "envoy")],
                ready: name != Self.failingPod)
        }
    }

    public func delete(_ ref: ObjectRef) async throws {
        _ = deleted.names.withLock { $0.insert(ref.name) }
    }
    public func restart(_ ref: ObjectRef) async throws {}
    public func scale(_ ref: ObjectRef, replicas: Int) async throws {}

    public func logs(pod: PodInfo, options: LogOptions) async throws -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            for line in Self.logLines { continuation.yield(line) }
            continuation.finish()
        }
    }

    public func forward(pod: PodInfo, port: Int) async throws -> any ForwardConnection {
        throw ClusterError.unsupported("The demo cluster has no pods to forward to.")
    }

    public func exec(pod: PodInfo, container: String, command: [String], terminal: Bool) async throws -> any ExecConnection {
        if terminal { DemoExecConnection(prompt: "root@\(pod.name):/app# ") } else { DemoFileConnection(command: command) }
    }

    /// The demo shell echoes keystrokes and prints a new prompt on Return, so it's always idle.
    public func shellActivity(pod: PodInfo, container: String, marker: String) async -> ShellActivity {
        .idle
    }

    public func shutdown() async {}

    // MARK: - Data

    /// Columns that `kubectl get` shows only with `-o wide`, by resource. The certificates entry
    /// matches the column priorities in cert-manager's Certificate CRD.
    static let wideColumns: [String: Set<String>] = [
        "certificates": ["Issuer", "Status"], "pods": ["IP", "Node"], "services": ["Selector"],
    ]

    /// Requests and limits in millicores and MiB, for pods whose name starts with the prefix.
    static let podResources: [(prefix: String, requests: (cpu: Int?, memory: Int?), limits: (cpu: Int?, memory: Int?))] = [
        ("checkout-api", (350, 448), (1200, 1152)),
        ("checkout-worker", (200, 256), (500, 512)),
        ("checkout-settlement-reconciler-backfill", (100, 128), (500, 256)),
        ("checkout-cache", (100, 512), (nil, 1024)),
        ("ledger", (1000, 2048), (nil, nil)),
        ("webhook-relay", (50, 64), (200, 128)),
    ]

    /// Current use in millicores and MiB. Only running pods have an entry.
    static let used: [String: (cpu: Int, memory: Int)] = [
        "checkout-api-7d9f8b6c4-m8wzn": (250, 311), "checkout-api-7d9f8b6c4-q4tjr": (4, 38), "checkout-api-7d9f8b6c4-x2kqp": (231, 296),
        "checkout-worker-5c6d7f9b8-hn2vd": (462, 489), "checkout-worker-5c6d7f9b8-zk7pl": (118, 204),
        "checkout-cache-0": (41, 640), "checkout-cache-1": (37, 598), "ledger-0": (1210, 2048), "ledger-1": (186, 1350),
        "webhook-relay-0": (12, 41), "webhook-relay-1": (9, 39),
        "ip-10-0-1-42": (1835, 6144), "ip-10-0-2-8": (2410, 9830), "ip-10-0-3-17": (620, 3100),
    ]

    static func allotment(of name: String, kind: MeteredKind) -> Allotment? {
        switch kind {
        case .node:
            return .node(allocatable: amounts(4000, 16384))
        case .pod:
            guard let resources = podResources.first(where: { name.hasPrefix($0.prefix) }) else { return nil }
            return .pod(
                requests: amounts(resources.requests.cpu, resources.requests.memory),
                limits: amounts(resources.limits.cpu, resources.limits.memory))
        }
    }

    static func amounts(_ millicores: Int?, _ mebibytes: Int?) -> ComputeAmounts {
        ComputeAmounts(cpu: millicores.map { Double($0) / 1000 }, memory: mebibytes.map { Double($0) * 0x1p20 })
    }

    /// Turns an age such as `41m` or `6d` into a creation date, so the Age column sorts.
    static func created(age: String) -> Date? {
        guard let unit = age.last, let count = Double(age.dropLast()) else { return nil }
        let seconds: Double? = switch unit {
        case "s": 1
        case "m": 60
        case "h": 3600
        case "d": 86400
        default: nil
        }
        return seconds.map { Date(timeIntervalSinceReferenceDate: 820_000_000 - count * $0) }
    }

    /// Returns the demo UID of an object. Names are unique within a kind, so the UID combines the
    /// kind and name.
    static func uid(kind: String, name: String) -> String {
        "\(kind.lowercased())-\(name)"
    }

    /// Maps each demo kind to the kinds that can own its objects.
    static let ownerKinds: [String: [(resource: String, kind: String, apiVersion: String)]] = [
        "Pod": [("replicasets", "ReplicaSet", "apps/v1"), ("statefulsets", "StatefulSet", "apps/v1"), ("jobs", "Job", "batch/v1")],
        "ReplicaSet": [("deployments", "Deployment", "apps/v1")],
        "Job": [("cronjobs", "CronJob", "batch/v1")],
    ]

    /// Maps the name of an object that two Deployments own, such as a shared ConfigMap, to those
    /// Deployments' names. The second Deployment is the object's controller. The first has a
    /// non-controller reference, so Kubernetes deletes the object only after both owners are gone.
    static let sharedOwners: [String: [String]] = [
        "checkout-config": ["checkout-api", "checkout-worker"],
    ]

    /// Returns a demo object's owners. A shared object's owners are the Deployments in
    /// ``sharedOwners``. Any other owned object has one controller. The object's name is the
    /// controller's name followed by a hash, an ordinal, or a schedule number.
    static func owners(of name: String, kind: String) -> [OwnerReference] {
        if let shared = sharedOwners[name] {
            return shared.map { OwnerReference(apiVersion: "apps/v1", kind: "Deployment", name: $0, uid: uid(kind: "Deployment", name: $0), controller: $0 == shared.last) }
        }
        guard let dash = name.lastIndex(of: "-") else { return [] }
        let prefix = String(name[..<dash])
        guard let owner = ownerKinds[kind]?.first(where: { tables[$0.resource]?.rows.contains { $0[0] == prefix } == true }) else { return [] }
        return [OwnerReference(apiVersion: owner.apiVersion, kind: owner.kind, name: prefix, uid: uid(kind: owner.kind, name: prefix), controller: true)]
    }

    static let tables: [String: (columns: [String], rows: [[String]])] = [
        // The server puts IP and Node after Age, but the demo reads each row's age from its last cell.
        "pods": (["Name", "Ready", "Status", "Restarts", "IP", "Node", "Age"], [
            ["checkout-api-7d9f8b6c4-m8wzn", "2/2", "Running", "0", "10.244.1.14", "ip-10-0-1-42", "6d"],
            ["checkout-api-7d9f8b6c4-q4tjr", "1/2", "CrashLoopBackOff", "17", "10.244.2.15", "ip-10-0-2-8", "41m"],
            ["checkout-api-7d9f8b6c4-x2kqp", "2/2", "Running", "0", "10.244.3.16", "ip-10-0-3-17", "6d"],
            ["checkout-worker-5c6d7f9b8-hn2vd", "1/1", "Running", "1", "10.244.1.17", "ip-10-0-1-42", "6d"],
            ["checkout-worker-5c6d7f9b8-zk7pl", "1/1", "Running", "0", "10.244.3.18", "ip-10-0-3-17", "6d"],
            ["checkout-settlement-reconciler-backfill-28891440-lp9sx", "0/1", "Completed", "0", "10.244.2.19", "ip-10-0-2-8", "2h"],
            ["checkout-cache-0", "1/1", "Running", "0", "10.244.1.20", "ip-10-0-1-42", "19d"],
            ["checkout-cache-1", "1/1", "Running", "0", "10.244.2.21", "ip-10-0-2-8", "19d"],
            ["ledger-0", "1/1", "Running", "0", "10.244.1.22", "ip-10-0-1-42", "33d"],
            ["ledger-1", "1/1", "Running", "0", "10.244.3.23", "ip-10-0-3-17", "33d"],
            ["webhook-relay-0", "1/1", "Running", "0", "10.244.1.24", "ip-10-0-1-42", "12d"],
            ["webhook-relay-1", "1/1", "Running", "0", "10.244.2.25", "ip-10-0-2-8", "12d"],
            ["webhook-relay-2", "0/1", "ImagePullBackOff", "0", "10.244.3.26", "ip-10-0-3-17", "9m"],
            ["webhook-relay-3", "0/1", "Pending", "0", "<none>", "", "3m"],
        ]),
        "deployments": (["Name", "Ready", "Up-to-date", "Available", "Age"], [
            ["checkout-api", "2/3", "3", "2", "48d"],
            ["checkout-worker", "2/2", "2", "2", "48d"],
            ["pgbouncer", "2/2", "2", "2", "90d"],
        ]),
        "replicasets": (["Name", "Desired", "Current", "Ready", "Age"], [
            ["checkout-api-7d9f8b6c4", "3", "3", "2", "6d"],
            ["checkout-worker-5c6d7f9b8", "2", "2", "2", "6d"],
        ]),
        "secrets": (["Name", "Type", "Data", "Age"], releaseRecords.map { ["sh.helm.release.v1.\($0.release).v\($0.version)", "helm.sh/release.v1", "1", "\($0.days)d"] }),
        "configmaps": (["Name", "Data", "Age"], [["checkout-config", "3", "48d"], ["kube-root-ca.crt", "1", "90d"]]),
        "statefulsets": (["Name", "Ready", "Age"], [["checkout-cache", "2/2", "19d"], ["ledger", "2/2", "33d"], ["webhook-relay", "2/4", "12d"]]),
        // The server puts Selector last, but the demo reads each row's age from its last cell.
        "services": (["Name", "Type", "Cluster-IP", "External-IP", "Port(s)", "Selector", "Age"], [
            ["checkout-api", "ClusterIP", "10.96.31.4", "<none>", "80/TCP,9901/TCP", "app=checkout-api", "48d"],
            ["checkout-cache", "ClusterIP", "None", "<none>", "6379/TCP", "app=checkout-cache", "19d"],
            ["ledger", "ClusterIP", "10.96.14.7", "<none>", "5432/TCP", "app=ledger", "33d"],
            ["webhook-relay", "LoadBalancer", "10.96.80.12", "203.0.113.24", "443:31443/TCP", "app=webhook-relay", "12d"],
        ]),
        "nodes": (["Name", "Status", "Roles", "Age", "Version"], [
            ["ip-10-0-1-42", "Ready", "<none>", "61d", "v1.33.2"],
            ["ip-10-0-2-8", "Ready", "<none>", "61d", "v1.33.2"],
            ["ip-10-0-3-17", "Ready,SchedulingDisabled", "<none>", "61d", "v1.33.2"],
        ]),
        "namespaces": (["Name", "Status", "Age"], [
            ["default", "Active", "400d"], ["ingress", "Active", "380d"], ["kube-system", "Active", "400d"],
            ["observability", "Active", "212d"], ["payments", "Active", "190d"],
        ]),
        "helmreleases": (["Name", "Ready", "Status", "Age"], [["webhook-relay", "False", "Helm upgrade failed: context deadline exceeded", "12d"]]),
        "applications": (["Name", "Sync Status", "Health Status", "Age"], [["checkout", "Synced", "Progressing", "48d"]]),
        "customresourcedefinitions": (["Name", "Age"], [["certificates.cert-manager.io", "48d"], ["issuers.cert-manager.io", "48d"]]),
        "certificates": (["Name", "Ready", "Secret", "Issuer", "Status", "Age"], [
            ["checkout-tls", "True", "checkout-tls", "letsencrypt", "Certificate is up to date and has not expired", "48d"],
            ["webhook-relay-tls", "False", "webhook-relay-tls", "letsencrypt", "Issuing certificate as Secret does not exist", "12d"],
        ]),
        "jobs": (["Name", "Status", "Completions", "Duration", "Age"], [["checkout-settlement-reconciler-backfill-28891440", "Complete", "1/1", "38s", "2h"]]),
        "cronjobs": (["Name", "Schedule", "Suspend", "Active", "Last Schedule", "Age"], [["checkout-settlement-reconciler-backfill", "0 */6 * * *", "False", "0", "2h", "48d"]]),
        "events": (["Last Seen", "Type", "Reason", "Object", "Message"], [
            ["2m", "Warning", "BackOff", "pod/checkout-api-7d9f8b6c4-q4tjr", "Back-off restarting failed container api"],
            ["9m", "Warning", "Failed", "pod/webhook-relay-2", "Failed to pull image \"registry.example.com/webhook-relay:2.9.0\": not found"],
            ["3m", "Warning", "FailedScheduling", "pod/webhook-relay-3", "0/3 nodes are available: 1 node(s) were unschedulable, 2 Insufficient memory"],
        ]),
    ]

    /// The labels and annotations of each demo object that belongs to a release, keyed by resource
    /// and name. Argo CD manages `checkout`, Flux manages `webhook-relay`, and Helm manages the
    /// others.
    static let releaseTags: [String: [String: String]] = {
        var tags: [String: [String: String]] = [:]
        for object in ["deployments/checkout-api", "deployments/checkout-worker", "statefulsets/checkout-cache", "cronjobs/checkout-settlement-reconciler-backfill"] {
            tags[object] = ["helm.sh/chart": "checkout-2.4.1", "argocd.argoproj.io/tracking-id": "checkout:\(object)"]
        }
        func helm(_ object: String, release: String, _ others: [String: String]) {
            tags[object] = others.merging(["meta.helm.sh/release-name": release, "meta.helm.sh/release-namespace": "payments"]) { $1 }
        }
        helm("statefulsets/ledger", release: "ledger", ["helm.sh/chart": "ledger-1.9.0"])
        helm("statefulsets/webhook-relay", release: "webhook-relay", ["helm.sh/chart": "webhook-relay-2.9.0", "helm.toolkit.fluxcd.io/name": "webhook-relay"])
        helm("deployments/pgbouncer", release: "pgbouncer", [:])

        let started = Date.now
        for (release, version, status, days) in releaseRecords {
            tags["secrets/sh.helm.release.v1.\(release).v\(version)"] = [
                "owner": "helm", "name": release, "version": "\(version)", "status": status,
                "modifiedAt": "\(Int(started.timeIntervalSince1970) - days * 86400)",
            ]
        }
        return tags
    }()

    static let releaseRecords: [(release: String, version: Int, status: String, days: Int)] = [
        ("ledger", 6, "superseded", 33), ("ledger", 7, "deployed", 6), ("webhook-relay", 11, "superseded", 12),
        ("webhook-relay", 12, "failed", 2), ("pgbouncer", 3, "deployed", 90), ("platform-crds", 2, "deployed", 48),
    ]

    /// The chart and the objects of each release, keyed by the release's name. `webhook-relay`
    /// includes a ConfigMap that the demo cluster doesn't have, so its table shows a missing object.
    static let releaseContents: [String: (chart: String, version: String, objects: [(apiVersion: String, kind: String, name: String)])] = [
        "checkout": ("checkout", "2.4.1", [
            ("apps/v1", "Deployment", "checkout-api"), ("apps/v1", "Deployment", "checkout-worker"), ("apps/v1", "StatefulSet", "checkout-cache"),
            ("batch/v1", "CronJob", "checkout-settlement-reconciler-backfill"), ("v1", "ConfigMap", "checkout-config"),
            ("v1", "Service", "checkout-api"), ("v1", "Service", "checkout-cache"), ("cert-manager.io/v1", "Certificate", "checkout-tls"),
        ]),
        "ledger": ("ledger", "1.9.0", [("v1", "Service", "ledger"), ("apps/v1", "StatefulSet", "ledger")]),
        "webhook-relay": ("webhook-relay", "2.9.0", [
            ("v1", "ConfigMap", "webhook-relay-routes"), ("v1", "Service", "webhook-relay"), ("apps/v1", "StatefulSet", "webhook-relay"),
            ("cert-manager.io/v1", "Certificate", "webhook-relay-tls"),
        ]),
        "pgbouncer": ("pgbouncer", "1.8.2", [("apps/v1", "Deployment", "pgbouncer")]),
        "platform-crds": ("platform-crds", "0.14.0", [
            ("apiextensions.k8s.io/v1", "CustomResourceDefinition", "certificates.cert-manager.io"),
            ("apiextensions.k8s.io/v1", "CustomResourceDefinition", "issuers.cert-manager.io"),
        ]),
    ]

    /// Returns the Secret that holds a release's Helm record, or nil when `name` isn't a record's name.
    static func record(named name: String) throws -> JSONValue? {
        guard let release = releaseRecords.first(where: { name == "sh.helm.release.v1.\($0.release).v\($0.version)" }),
              let contents = releaseContents[release.release] else { return nil }
        let manifest = contents.objects
            .map { "---\napiVersion: \($0.apiVersion)\nkind: \($0.kind)\nmetadata:\n  name: \($0.name)\n" }.joined()
        let isOld = release.status == "superseded"
        let version = isOld ? "1.8.2" : contents.version
        let record: [String: Any] = [
            "chart": ["metadata": ["name": contents.chart, "version": version]],
            "manifest": manifest + "spec:\n  replicas: \(isOld ? 2 : 4)\n  image: registry.example.com/\(contents.chart):\(version)\n",
            "config": ["image": ["tag": version], "replicas": isOld ? 2 : 4, "logLevel": "info"],
            "info": [
                "description": release.status == "failed"
                    ? "Upgrade \"\(release.release)\" failed: resource StatefulSet/payments/\(release.release) not ready. status: InProgress, message: Ready: 2/4\ncontext deadline exceeded"
                    : "Upgrade complete",
                "notes": "Connect to \(release.release) on port 443:\n\n  kubectl port-forward --namespace payments service/\(release.release) 8443:443\n",
            ],
        ]
        let stored = Data(try JSONSerialization.data(withJSONObject: record).base64EncodedString().utf8).base64EncodedString()
        return .object(["data": .object(["release": .string(stored)])])
    }

    /// Returns the Argo CD Application that manages a release.
    static func application(named name: String) -> JSONValue {
        let resources = (releaseContents[name]?.objects ?? []).map { object in
            let group = object.apiVersion.split(separator: "/").dropLast().joined()
            return JSONValue.object([
                "group": .string(group), "kind": .string(object.kind), "namespace": .string("payments"), "name": .string(object.name),
            ])
        }
        return .object(["metadata": .object(["name": .string(name)]), "status": .object(["resources": .array(resources)])])
    }

    static let logLines = [
        "2026-03-14T14:02:11.103482Z INFO  starting checkout-api rev 4f1c2ab",
        "2026-03-14T14:02:11.220915Z INFO  config loaded from /etc/checkout/config.yaml",
        "2026-03-14T14:02:12.004120Z INFO  connecting to ledger at ledger.payments.svc:5432",
        "2026-03-14T14:02:12.310044Z WARN  pool: 0 of 20 connections ready",
        "2026-03-14T14:02:17.311870Z WARN  retry 1/3 dial tcp 10.96.14.7:5432",
        "2026-03-14T14:02:22.313002Z WARN  retry 2/3 dial tcp 10.96.14.7:5432",
        "2026-03-14T14:02:27.314561Z WARN  retry 3/3 dial tcp 10.96.14.7:5432",
        "2026-03-14T14:02:27.901337Z ERROR password authentication failed for user \"checkout\"",
        "2026-03-14T14:02:27.901902Z FATAL cannot start without ledger, exiting",
    ]

    static func objectJSON(name: String, kind: String) -> String {
        let app = ["checkout-api", "checkout-worker", "checkout-cache", "webhook-relay", "ledger", "pgbouncer"].first(where: name.hasPrefix) ?? name
        let references = owners(of: name, kind: kind).map {
            #"{"apiVersion":"\#($0.apiVersion)","kind":"\#($0.kind)","name":"\#($0.name)","uid":"\#($0.uid)","controller":\#($0.controller)}"#
        }
        let owner = references.isEmpty ? "" : #","ownerReferences":[\#(references.joined(separator: ","))]"#
        let metadata = """
            "metadata":{"name":"\(name)","namespace":"payments","uid":"\(uid(kind: kind, name: name))","creationTimestamp":"2026-03-14T13:21:40Z",
            "labels":{"app":"\(app)"},"annotations":{"checksum/config":"9b1d4e0"}\(owner)}
            """
        let selector = "\"selector\":{\"matchLabels\":{\"app\":\"\(app)\"}}"
        let body = switch kind {
        case "Pod": podBody
        case "Deployment", "StatefulSet", "DaemonSet", "ReplicaSet":
            """
            "spec":{"replicas":3,"serviceName":"\(app)",\(selector),"strategy":{"type":"RollingUpdate"}},
            "status":{"replicas":3,"readyReplicas":2,"updatedReplicas":3,
            "conditions":[{"type":"Available","status":"False","reason":"MinimumReplicasUnavailable","message":"Deployment does not have minimum availability."},
            {"type":"Progressing","status":"True","reason":"NewReplicaSetAvailable"}]}
            """
        case "Job":
            """
            "spec":{"completions":1,\(selector)},
            "status":{"succeeded":1}
            """
        case "Service":
            """
            "spec":{"type":"ClusterIP","clusterIP":"10.96.31.4","selector":{"app":"\(app)"},
            "ports":[{"name":"http","port":80,"targetPort":"http","protocol":"TCP"},{"name":"admin","port":9901,"targetPort":9901,"protocol":"TCP"}]}
            """
        case "Node":
            """
            "spec":{"providerID":"aws:///us-east-1a/i-0a1b2c3d4e5f60718","podCIDR":"10.244.1.0/24"},
            "status":{"nodeInfo":{"kubeletVersion":"v1.33.2","osImage":"Bottlerocket OS 1.42.0","architecture":"arm64"},
            "conditions":[{"type":"Ready","status":"True","reason":"KubeletReady"},{"type":"MemoryPressure","status":"False"}]}
            """
        case "Certificate":
            """
            "spec":{"secretName":"\(name)","dnsNames":["checkout.example.com"],"issuerRef":{"kind":"ClusterIssuer","name":"letsencrypt"}},
            "status":{"notAfter":"2026-06-12T13:21:40Z","renewalTime":"2026-05-13T13:21:40Z",
            "conditions":[{"type":"Ready","status":"True","reason":"Ready","message":"Certificate is up to date and has not expired"}]}
            """
        default: "\"spec\":{}"
        }
        return "{\"apiVersion\":\"v1\",\"kind\":\"\(kind)\",\(metadata),\(body)}"
    }

    private static let podBody = """
        "spec":{"nodeName":"ip-10-0-2-8","serviceAccountName":"checkout",
        "containers":[{"name":"api","image":"registry.example.com/checkout-api:4f1c2ab","ports":[{"name":"http","containerPort":8080,"protocol":"TCP"}]},
        {"name":"envoy","image":"envoyproxy/envoy:v1.34.1","ports":[{"name":"admin","containerPort":9901,"protocol":"TCP"}]}]},
        "status":{"phase":"Running","podIP":"10.244.2.19","qosClass":"Burstable",
        "conditions":[{"type":"Ready","status":"False","reason":"ContainersNotReady","message":"containers with unready status: [api]"},
        {"type":"PodScheduled","status":"True"}],
        "containerStatuses":[{"name":"api","restartCount":17,"state":{"waiting":{"reason":"CrashLoopBackOff"}}},
        {"name":"envoy","restartCount":0,"state":{"running":{}}}]}
        """

    static let yaml = """
        apiVersion: v1
        kind: KIND
        metadata:
          name: NAME
          namespace: payments
          labels:
            app: checkout-api
            pod-template-hash: 7d9f8b6c4
          annotations:
            checksum/config: 9b1d4e0
          resourceVersion: "48120"
        spec:
          serviceAccountName: checkout
          nodeName: ip-10-0-2-8
          containers:
            - name: api
              image: registry.example.com/checkout-api:4f1c2ab
              ports:
                - name: http
                  containerPort: 8080
              env:
                - name: LEDGER_DSN
                  valueFrom:
                    secretKeyRef:
                      name: checkout-db
                      key: dsn
              resources:
                requests:
                  cpu: 250m
                  memory: 256Mi
                limits:
                  memory: 512Mi
            - name: envoy
              image: envoyproxy/envoy:v1.34.1
        status:
          phase: Running
          podIP: 10.244.2.19
        """
}

/// A fake shell for the demo cluster that echoes what you type. It starts with the output of `ls`
/// and prints a new prompt when you press Return.
final class DemoExecConnection: ExecConnection {
    private let prompt: String
    private let output: AsyncStream<Data>
    private let continuation: AsyncStream<Data>.Continuation

    init(prompt: String) {
        self.prompt = prompt
        (output, continuation) = AsyncStream.makeStream()
        continuation.yield(Data("\(prompt)ls\r\nconfig  migrations  server  static\r\n\(prompt)".utf8))
    }

    func send(_ message: Data) async throws {
        guard message.first == 0 else { return }
        let typed = message.dropFirst()
        continuation.yield(typed.contains(13) ? Data("\r\n\(prompt)".utf8) : Data(typed))
    }

    func receive() async throws -> ExecFrame? {
        for await data in output { return .output(data) }
        throw CancellationError()
    }

    func close() {
        continuation.finish()
    }
}

/// Answers the scripts of ``FileScript`` from an invented file tree. An upload succeeds and changes
/// nothing. A download of `core.dump` stops partway and waits, so a test or a snapshot can catch
/// a copy in progress.
final class DemoFileConnection: ExecConnection {
    private static let folders: [String: [String]] = [
        "/": ["app/", "etc/", "tmp/", "var/"],
        "/app": ["config/", "migrations/", "static/", ".env", "core.dump", "server"],
        "/app/config": ["secrets/", "features.json", "server.yaml", "settings.toml"],
        "/etc": ["ssl/", "hostname", "hosts", "resolv.conf"],
    ]
    private static let contents = Data("port: 8080\nlog_level: info\n".utf8)
    private static let dumpSize = 40 * 1024 * 1024

    private let frames: AsyncStream<ExecFrame>
    private let continuation: AsyncStream<ExecFrame>.Continuation
    /// The number of input bytes that an upload still expects.
    private let remaining = Mutex(0)

    init(command: [String]) {
        (frames, continuation) = AsyncStream.makeStream()
        let script = command[safe: 2]
        let path = command[safe: 4] ?? ""
        switch script {
        case FileScript.list:
            let folder = path.isEmpty ? "/app" : path == "/" ? path : path.hasSuffix("/") ? String(path.dropLast()) : path
            guard let names = Self.folders[folder] else {
                finish(errors: "sh: cd: can't cd to \(path): No such file or directory", code: 2)
                return
            }
            let fields = [folder] + names.map { $0.hasSuffix("/") ? "d\($0.dropLast())" : "f\($0)" }
            continuation.yield(.output(Data(fields.map { $0 + "\0" }.joined().utf8)))
            finish()
        case FileScript.kind:
            continuation.yield(.output(Data(Self.kind(of: path).rawValue.utf8)))
            finish()
        case FileScript.download where path == "/app/core.dump":
            continuation.yield(.output(Data("f\(Self.dumpSize)\n".utf8) + Data(count: Self.dumpSize / 3)))
        case FileScript.download where Self.kind(of: path) == .file:
            continuation.yield(.output(Data("f\(Self.contents.count)\n".utf8) + Self.contents))
            finish()
        case FileScript.reportingExit(FileScript.uploadFile), FileScript.reportingExit(FileScript.uploadFolder):
            let size = Int(path) ?? 0
            remaining.withLock { $0 = size }
            if size == 0 { finish() }
        default:
            finish(errors: "The demo cluster can't copy \(path).", code: 1)
        }
    }

    private static func kind(of path: String) -> PathKind {
        if folders[path] != nil { return .folder }
        let parts = TypedPath(path, workingDirectory: "/")
        let folder = parts.folder == "/" ? "/" : String(parts.folder.dropLast())
        return switch folders[folder] {
        case let names? where names.contains(parts.name): .file
        case let names? where names.contains(parts.name + "/"): .folder
        default: .missing
        }
    }

    private func finish(errors: String = "", code: Int = 0) {
        if !errors.isEmpty { continuation.yield(.errorOutput(Data(errors.utf8))) }
        continuation.yield(.status(.exited(code: code)))
    }

    func send(_ message: Data) async throws {
        let done = remaining.withLock { remaining in
            remaining -= message.count - 1
            return remaining <= 0
        }
        if done { finish() }
    }

    func receive() async throws -> ExecFrame? {
        for await frame in frames { return frame }
        throw CancellationError()
    }

    func close() {
        continuation.finish()
    }
}
