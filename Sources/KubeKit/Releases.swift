import Foundation

extension ResourceType {
    /// The type of the rows in the Managed Releases table. The API server doesn't serve this type,
    /// so ``ClusterClient/releases(namespace:labelSelector:)`` builds the rows. The empty verb list
    /// turns off every change, such as Delete.
    public static let managedRelease = ResourceType(
        group: "binnacle", version: "v1", resource: "managedreleases", kind: "ManagedRelease", namespaced: true, verbs: [])

    /// The type of object that Helm stores its release records in.
    static let secret = ResourceType(group: "", version: "v1", resource: "secrets", kind: "Secret", namespaced: true)

    /// The workloads whose labels and annotations show which release they belong to.
    static let releaseWorkloads = [
        ResourceType(group: "apps", version: "v1", resource: "deployments", kind: "Deployment", namespaced: true),
        ResourceType(group: "apps", version: "v1", resource: "statefulsets", kind: "StatefulSet", namespaced: true),
        ResourceType(group: "apps", version: "v1", resource: "daemonsets", kind: "DaemonSet", namespaced: true),
        ResourceType(group: "batch", version: "v1", resource: "cronjobs", kind: "CronJob", namespaced: true),
    ]
}

/// The tool that installs and upgrades a release.
public enum ReleaseManager: String, Sendable, Hashable {
    case helm = "Helm"
    case flux = "Flux"
    case argoCD = "Argo CD"
}

/// The latest revision in a release's Helm records, read from the labels on the record's Secret.
public struct ReleaseRevision: Sendable, Hashable {
    public let number: Int
    /// Helm's status, such as `deployed`, `failed`, or `pending-upgrade`.
    public let status: String
    public let updated: Date?
    /// The Secret that stores the record.
    public let record: ObjectRef
}

/// One chart installed in the cluster, whether Helm, Flux, or Argo CD manages it.
public struct Release: Sendable, Equatable {
    public struct ID: Sendable, Hashable {
        public let namespace: String
        public let name: String
    }

    /// What Helm's records say about the release.
    public enum History: Sendable, Equatable {
        /// There are no records, or the user can't read them.
        case none
        case latest(ReleaseRevision)
        /// Argo CD took the release over and doesn't update Helm's records.
        case outdated
    }

    /// A custom resource that tells Argo CD or Flux to install the release.
    public struct Source: Sendable, Equatable {
        public let object: OwnerReference
        /// Nil when the workload's metadata doesn't include the namespace. In that case, the
        /// Application is in Argo CD's own namespace, which can have any name.
        public let namespace: String?
    }

    public struct ReadyCount: Sendable, Equatable {
        public var ready = 0
        public var wanted = 0
    }

    public let id: ID
    public let manager: ReleaseManager
    /// The charts that the workloads' labels name, such as `ledger-1.9.0`. A release with subcharts
    /// can have several.
    public let charts: Set<String>
    /// Whether any workload lacks a chart label. If one does, `charts` may be missing the release's
    /// own chart.
    public let hasUnlabeledWorkload: Bool
    /// How many workloads are fully ready. Nil when the release has no Deployments, StatefulSets,
    /// or DaemonSets.
    public let ready: ReadyCount?
    public let history: History
    /// The Deployments, StatefulSets, DaemonSets, and CronJobs that belong to the release.
    public let workloads: [ObjectRef]
    /// The Argo CD Application or Flux HelmRelease that manages the release. Nil when Helm manages it.
    public let source: Source?

    /// The release's own chart, or nil when the labels don't say which one it is.
    public var chart: String? {
        charts.first { Self.chartName($0) == id.name } ?? (charts.count == 1 && !hasUnlabeledWorkload ? charts.first : nil)
    }

    /// Removes the version from a chart label: `cert-tools-v1.18.2` becomes `cert-tools`.
    private static func chartName(_ chart: String) -> String {
        chart.replacing(/-v?\d+\..*$/, with: "")
    }
}

// MARK: - Grouping

extension Release {
    /// The release's own namespace and the namespaces of its workloads.
    var namespaces: [String] { Set([id.namespace] + workloads.compactMap(\.namespace)).sorted() }

    /// Groups workloads into releases and adds Helm's records. The result includes releases that
    /// have only records, such as a chart of custom resource definitions, unless
    /// `includesRecordOnly` is false.
    static func grouping(workloads: [(type: ResourceType, table: ResourceTable)], records: ResourceTable, includesRecordOnly: Bool = true) -> [Release] {
        struct Group {
            var managers: Set<ReleaseManager> = []
            var charts: Set<String> = []
            var hasUnlabeledWorkload = false
            var ready: ReadyCount?
            var workloads: [ObjectRef] = []
            var sources: [ReleaseManager: Source] = [:]
        }
        var groups: [ID: Group] = [:]
        // Maps a record's namespace and name to its release, where the two differ.
        var releaseOfRecord: [ID: ID] = [:]

        for (type, table) in workloads {
            for row in table.rows {
                guard let mark = Mark(row) else { continue }
                var group = groups[mark.id] ?? Group()
                group.managers.insert(mark.manager)
                group.workloads.append(ObjectRef(type: type, namespace: row.namespace, name: row.name))
                if let source = mark.source, group.sources[mark.manager]?.namespace == nil { group.sources[mark.manager] = source }
                if let chart = mark.chart { group.charts.insert(chart) } else { group.hasUnlabeledWorkload = true }
                if let isReady = table.isReady(row) {
                    var count = group.ready ?? ReadyCount()
                    count.wanted += 1
                    if isReady { count.ready += 1 }
                    group.ready = count
                }
                groups[mark.id] = group
                if let recordID = mark.recordID { releaseOfRecord[recordID] = mark.id }
            }
        }

        var latest: [ID: ReleaseRevision] = [:]
        for row in records.rows {
            guard let namespace = row.namespace, let name = row.tags["name"], let revision = ReleaseRevision(row) else { continue }
            let recordID = ID(namespace: namespace, name: name)
            let id = releaseOfRecord[recordID] ?? recordID
            if revision.number > latest[id]?.number ?? 0 { latest[id] = revision }
        }
        // `helm uninstall --keep-history` keeps an uninstalled release's records, so this skips a
        // release whose latest status is `uninstalled`.
        for (id, revision) in latest where includesRecordOnly && groups[id] == nil && revision.status != "uninstalled" {
            groups[id] = Group(managers: [.helm])
        }

        return groups.map { id, group in
            let manager: ReleaseManager = group.managers.contains(.argoCD) ? .argoCD : group.managers.contains(.flux) ? .flux : .helm
            let history = latest[id].map { manager == .argoCD ? History.outdated : .latest($0) } ?? .none
            return Release(
                id: id, manager: manager, charts: group.charts, hasUnlabeledWorkload: group.hasUnlabeledWorkload,
                ready: group.ready, history: history, workloads: group.workloads, source: group.sources[manager])
        }
        .sorted { ($0.id.name, $0.id.namespace) < ($1.id.name, $1.id.namespace) }
    }

    /// The release that a workload belongs to, read from its labels and annotations.
    private struct Mark {
        let id: ID
        let manager: ReleaseManager
        let chart: String?
        /// The namespace and name of the release's Helm records, if they can differ from `id`.
        let recordID: ID?
        let source: Source?

        /// Returns nil for a workload that didn't come from a chart. Operators copy a custom
        /// resource's labels to the workloads they create, so this also skips workloads that have
        /// an owner.
        init?(_ row: ResourceTable.Row) {
            guard let namespace = row.namespace, row.owners.isEmpty else { return nil }
            let tags = row.tags
            // A label can't contain a plus sign, so charts replace it with an underscore.
            chart = (tags["helm.sh/chart"] ?? tags["chart"])?.replacing("_", with: "+")
            let helmID = tags["meta.helm.sh/release-name"].map {
                ID(namespace: tags["meta.helm.sh/release-namespace"] ?? namespace, name: $0)
            }
            guard chart != nil || helmID != nil || tags["app.kubernetes.io/managed-by"] == "Helm" else { return nil }

            if let application = tags["argocd.argoproj.io/tracking-id"]?.prefix(while: { $0 != ":" }), !application.isEmpty {
                manager = .argoCD
                // The ID starts with `<namespace>_` when the Application is outside Argo CD's namespace.
                let parts = application.split(separator: "_")
                id = ID(namespace: namespace, name: String(parts.last ?? application))
                source = Source(
                    object: OwnerReference(apiVersion: "argoproj.io/v1alpha1", kind: "Application", name: id.name, uid: "", controller: true),
                    namespace: parts.count == 2 ? String(parts[0]) : nil)
                recordID = helmID
            } else {
                guard let id = helmID ?? (tags["app.kubernetes.io/instance"] ?? tags["release"]).map({ ID(namespace: namespace, name: $0) })
                else { return nil }
                self.id = id
                let helmRelease = tags["helm.toolkit.fluxcd.io/name"]
                manager = helmRelease == nil ? .helm : .flux
                source = helmRelease.map {
                    Source(
                        object: OwnerReference(apiVersion: "helm.toolkit.fluxcd.io/v2", kind: "HelmRelease", name: $0, uid: "", controller: true),
                        namespace: tags["helm.toolkit.fluxcd.io/namespace"] ?? namespace)
                }
                // Flux stores records in the HelmRelease's namespace, which can differ from the
                // namespace that it installs the chart in.
                recordID = tags["helm.toolkit.fluxcd.io/namespace"].map { ID(namespace: $0, name: id.name) }
            }
        }
    }
}

extension ReleaseRevision {
    /// Reads a row of the Secrets table. Returns nil when the Secret isn't a Helm record.
    init?(_ row: ResourceTable.Row) {
        guard row.tags["owner"] == "helm", let number = row.tags["version"].flatMap(Int.init), let status = row.tags["status"] else { return nil }
        self.number = number
        self.status = status
        updated = row.tags["modifiedAt"].flatMap(Double.init).map(Date.init(timeIntervalSince1970:)) ?? row.created
        record = ObjectRef(type: .secret, namespace: row.namespace, name: row.name)
    }
}

extension ResourceTable {
    /// Whether every pod that a workload wants is ready. Nil for a CronJob, whose table has no
    /// Ready column.
    fileprivate func isReady(_ row: Row) -> Bool? {
        readyText(row).flatMap(Health.fraction).map { $0.ready >= $0.wanted }
    }
}

// MARK: - Listing

/// The releases in a namespace or cluster, and what couldn't be listed.
public struct ReleaseList: Sendable, Equatable {
    public let releases: [Release]
    /// A message that says which types the user isn't allowed to list, and what's missing as a
    /// result. Nil when the user can list every type.
    public let problem: String?

    public static let empty = ReleaseList(releases: [], problem: nil)

    /// Returns the rows of the Managed Releases table. `recordCharts` has the charts read from
    /// Helm's records.
    public func table(recordCharts: [ReleaseRevision: String] = [:], now: Date = .now) -> ResourceTable {
        let columns = ["Name", "Ready", "Status", "Chart", "Managed By", "Revision", "Updated"]
        return ResourceTable(columns: columns.map { ResourceTable.Column(name: $0) }, rows: releases.map { release in
            let ready = release.ready.map { "\($0.ready)/\($0.wanted)" } ?? ""
            var revision: ReleaseRevision?
            var status = ""
            switch release.history {
            case .none: break
            case .latest(let latest): (revision, status) = (latest, latest.status)
            case .outdated: status = "old record"
            }
            let chart = release.chart ?? revision.flatMap { recordCharts[$0] }
                ?? (release.charts.count > 1 ? "\(release.charts.count) charts" : release.charts.first ?? "")
            return ResourceTable.Row(
                id: "\(release.id.namespace)/\(release.id.name)", name: release.id.name, namespace: release.id.namespace,
                created: revision?.updated, owners: release.source.map { [$0.object] } ?? [],
                cells: [
                    .text(release.id.name), .text(ready), .text(status), .text(chart), .text(release.manager.rawValue),
                    revision.map { .number(Double($0.number)) } ?? .empty,
                    revision?.updated.map { .age(since: $0, now: now) } ?? .empty,
                ])
        })
    }

    /// The latest revision of each release whose labels don't say which chart is its own.
    /// `WindowModel` reads the charts from these revisions' records.
    public var revisionsWithUnknownCharts: [ReleaseRevision] {
        releases.compactMap { release in
            guard release.chart == nil, case .latest(let revision) = release.history else { return nil }
            return revision
        }
    }
}

extension ResourceTable.Cell {
    /// Returns a cell that shows an age such as `41m` or `6d` and sorts by the number of seconds.
    static func age(since date: Date, now: Date) -> Self {
        let seconds = max(0, now.timeIntervalSince(date))
        let text = switch seconds {
        case ..<120: "\(Int(seconds))s"
        case ..<7200: "\(Int(seconds / 60))m"
        case ..<172_800: "\(Int(seconds / 3600))h"
        default: "\(Int(seconds / 86400))d"
        }
        return .measured(seconds, text)
    }
}

extension ClusterClient {
    /// Lists the releases in a namespace, or in every namespace when it's nil. With a label selector,
    /// lists only the releases that have a matching workload.
    ///
    /// The requests return only metadata, so this never downloads what a Secret contains. When the
    /// user isn't allowed to list some of the types, the list contains the releases found through
    /// the other types, and its `problem` says what's missing.
    public func releases(namespace: String?, labelSelector: String?) async throws -> ReleaseList {
        async let secrets = tableIfAllowed(.secret, namespace: namespace, labelSelector: "owner=helm")
        let workloads = try await withThrowingTaskGroup(of: (ResourceType, ResourceTable?).self) { tasks in
            for type in ResourceType.releaseWorkloads {
                tasks.addTask { (type, try await tableIfAllowed(type, namespace: namespace, labelSelector: labelSelector)) }
            }
            return try await tasks.reduce(into: [ResourceType: ResourceTable?]()) { $0.updateValue($1.1, forKey: $1.0) }
        }
        let records = try await secrets
        let refused = ResourceType.releaseWorkloads.filter { workloads[$0] == .some(.none) }
        if refused.count == ResourceType.releaseWorkloads.count, records == nil {
            throw ClusterError.unsupported("You aren't allowed to list workloads or Secrets here.")
        }

        let releases = Release.grouping(
            workloads: workloads.compactMap { type, table in table.map { (type, $0) } }, records: records ?? .empty, includesRecordOnly: labelSelector == nil)
        var problems: [String] = []
        if !refused.isEmpty {
            problems.append("You can't list \(refused.map(\.title).formatted(.list(type: .or))), so some releases may be missing.")
        }
        if records == nil { problems.append("You can't list Secrets, so Helm's statuses and revisions are missing.") }
        return ReleaseList(releases: releases, problem: problems.isEmpty ? nil : problems.joined(separator: " "))
    }

    /// Lists a type, or returns nil when the server says that the user isn't allowed to.
    func tableIfAllowed(_ type: ResourceType, namespace: String?, labelSelector: String?) async throws -> ResourceTable? {
        do {
            return try await table(type, namespace: namespace, labelSelector: labelSelector, fieldSelector: nil)
        } catch TransportError.status(403, _) {
            return nil
        }
    }

    /// Yields each time a workload or a Helm record changes.
    public func releaseChanges(namespace: String?) -> AsyncStream<Void> {
        releaseChanges(records: namespace, workloads: [namespace])
    }

    /// Yields each time a Helm record changes in the namespace that stores the release's records,
    /// or a workload changes in one of the release's namespaces.
    public func changes(in release: Release) -> AsyncStream<Void> {
        let records = if case .latest(let revision) = release.history { revision.record.namespace } else { release.id.namespace }
        return releaseChanges(records: records, workloads: release.namespaces)
    }

    private func releaseChanges(records: String?, workloads: [String?]) -> AsyncStream<Void> {
        let streams = [changes(.secret, namespace: records, labelSelector: "owner=helm")]
            + workloads.flatMap { namespace in
                ResourceType.releaseWorkloads.map { changes($0, namespace: namespace, labelSelector: nil) }
            }
        return AsyncStream { continuation in
            let tasks = streams.map { stream in
                Task { for await _ in stream { continuation.yield() } }
            }
            continuation.onTermination = { _ in tasks.forEach { $0.cancel() } }
        }
    }

    /// Reads the chart's name and version, such as `ledger-1.9.0`, from a Helm record.
    public func chart(inRecord ref: ObjectRef) async throws -> String {
        try HelmRecord(secret: try await object(ref)).chart
    }
}
