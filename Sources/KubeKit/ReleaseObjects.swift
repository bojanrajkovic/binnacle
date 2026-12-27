import Foundation
import Yams

extension ResourceType {
    /// The type of the table that lists a release's objects. Binnacle defines this type, and the
    /// API server doesn't serve it. Each row has the type of its own object.
    public static let releaseObject = ResourceType(
        group: "binnacle", version: "v1", resource: "objects", kind: "Object", namespaced: true, verbs: [])
}

/// An object that a release installs, as listed in the release's manifest or Argo CD Application.
struct InstalledObject: Hashable, Sendable {
    let group: String
    let kind: String
    /// Nil when the manifest doesn't set a namespace.
    let namespace: String?
    let name: String

    init(group: String, kind: String, namespace: String?, name: String) {
        self.group = group
        self.kind = kind
        // A chart can render an empty namespace. Helm then uses the release's namespace.
        self.namespace = namespace?.isEmpty == true ? nil : namespace
        self.name = name
    }

    init(_ ref: ObjectRef) {
        self.init(group: ref.type.group, kind: ref.type.kind, namespace: ref.namespace, name: ref.name)
    }

    /// Reads one object from a manifest. Returns nil when the object has no kind or name.
    private init?(_ node: Node) {
        guard let kind = node["kind"]?.string, let name = node["metadata"]?["name"]?.string else { return nil }
        let version = node["apiVersion"]?.string?.split(separator: "/") ?? []
        self.init(group: version.count == 2 ? String(version[0]) : "", kind: kind, namespace: node["metadata"]?["namespace"]?.string, name: name)
    }

    /// Lists the objects in a Helm manifest, which is a series of YAML documents, and counts the
    /// documents that don't parse. A document can also be a List of objects.
    ///
    /// Helm accepts a mapping that repeats a key, but Yams rejects it. This function parses each
    /// document separately, so a repeated key in one document doesn't affect the others.
    static func inManifest(_ manifest: String) -> (objects: [InstalledObject], unreadable: Int) {
        var documents: [[Substring]] = [[]]
        for line in manifest.split(whereSeparator: \.isNewline) {
            if line.hasPrefix("---") { documents.append([line.dropFirst(3)]) } else { documents[documents.count - 1].append(line) }
        }

        var objects: [InstalledObject] = []
        var unreadable = 0
        for document in documents {
            do {
                guard let node = try Yams.compose(yaml: document.joined(separator: "\n")) else { continue }
                if node["kind"]?.string?.hasSuffix("List") == true, let items = node["items"]?.sequence {
                    objects += items.compactMap(InstalledObject.init)
                } else if let object = InstalledObject(node) {
                    objects.append(object)
                }
            } catch {
                unreadable += 1
            }
        }
        return (objects, unreadable)
    }

    /// Lists the objects in an Argo CD Application's status, without its hooks.
    static func inApplication(_ application: JSONValue) -> [InstalledObject] {
        application.status.resources.array.compactMap { resource in
            guard resource.hook.bool != true, let kind = resource.kind.string, let name = resource.name.string else { return nil }
            return InstalledObject(group: resource.group.string ?? "", kind: kind, namespace: resource.namespace.string, name: name)
        }
    }
}

/// The objects that a release should have in the cluster.
public struct ReleaseContents: Sendable, Equatable {
    /// The revision whose manifest the objects came from. Nil for an Argo CD release.
    let revision: ReleaseRevision?
    let objects: [InstalledObject]
    /// A message that says what's missing from the list and why. Nil when the list is complete.
    public let problem: String?
}

extension ClusterClient {
    /// Reads the list of objects that a release installs from the latest Helm record's manifest or
    /// from the Argo CD Application's status. If it can't read either, returns the release's
    /// workloads and a message that says why.
    ///
    /// Pass the last result as `known` to skip reading the record when the revision hasn't changed.
    public func contents(of release: Release, types: [ResourceType], known: ReleaseContents?) async throws -> ReleaseContents {
        let reason: String
        do {
            if release.manager == .argoCD {
                return ReleaseContents(revision: nil, objects: InstalledObject.inApplication(try await application(of: release, types: types)), problem: nil)
            }
            guard case .latest(let revision) = release.history else { throw ClusterError.unsupported("Helm's record isn't available.") }
            let records = try await table(
                .secret, namespace: revision.record.namespace, labelSelector: "owner=helm,name=\(release.id.name)", fieldSelector: nil)
            let latest = records.rows.compactMap(ReleaseRevision.init).max { $0.number < $1.number }
            // `helm uninstall` deletes the records. With `--keep-history`, it sets the latest
            // record's status to `uninstalled` instead.
            guard let latest, latest.status != "uninstalled" else { return ReleaseContents(revision: nil, objects: [], problem: nil) }
            if let known, known.revision == latest { return known }
            let manifest = try HelmRecord(secret: try await object(latest.record)).manifest
            let (objects, unreadable) = InstalledObject.inManifest(manifest)
            return ReleaseContents(
                revision: latest, objects: objects,
                problem: unreadable == 0 ? nil : "Binnacle can't read \(unreadable) of the manifest's YAML documents, so some objects may be missing from this list.")
        } catch let error as TransportError {
            guard case .status(let code, _) = error, [403, 404].contains(code) else { throw error }
            reason = error.localizedDescription
        } catch let error as ClusterError {
            reason = error.localizedDescription
        } catch let error as HelmRecord.Problem {
            reason = error.localizedDescription
        }

        var workloads: [ObjectRef] = []
        for namespace in release.namespaces {
            workloads += try await releases(namespace: namespace, labelSelector: nil).releases.first { $0.id == release.id }?.workloads ?? []
        }
        return ReleaseContents(revision: nil, objects: workloads.map(InstalledObject.init), problem: "This list has only workloads. \(reason)")
    }

    private func application(of release: Release, types: [ResourceType]) async throws -> JSONValue {
        guard let type = types.first(where: { $0.group == "argoproj.io" && $0.kind == "Application" }) else {
            throw ClusterError.unsupported("The cluster doesn't serve Argo CD's Application type.")
        }
        // If the tracking ID has no namespace, the Application is in Argo CD's own namespace. That
        // namespace can have any name, so this searches all of them.
        let found = try await table(type, namespace: release.applicationNamespace, labelSelector: nil, fieldSelector: "metadata.name=\(release.id.name)")
        guard !found.rows.isEmpty else { throw ClusterError.unsupported("The Application \(release.id.name) doesn't exist.") }
        let refs = found.rows.map { ObjectRef(type: type, namespace: $0.namespace, name: $0.name) }
        if refs.count == 1 { return try await object(refs[0]) }

        // Applications in different namespaces can have the same name. The right one lists the
        // release's workloads.
        let workloads = Set(release.workloads.map(InstalledObject.init))
        for ref in refs {
            let application = try await object(ref)
            if !workloads.isDisjoint(with: InstalledObject.inApplication(application)) { return application }
        }
        throw ClusterError.unsupported("Several Applications are called \(release.id.name), and none of them lists this release's workloads.")
    }

    /// Lists each kind of object in `contents` once, and returns a table with a row for every object.
    /// With a label selector, the table has only the live objects that match.
    public func table(
        of contents: ReleaseContents, in release: Release, types: [ResourceType], labelSelector: String?
    ) async throws -> ResourceTable {
        let expected = contents.objects.map { object in
            let type = types.first { $0.group == object.group && $0.kind == object.kind }
            return ExpectedObject(object: object, ref: type.map { ObjectRef(type: $0, namespace: object.namespace ?? release.id.namespace, name: object.name) })
        }
        let lists = Set(expected.compactMap(\.list))
        let tables = try await withThrowingTaskGroup(of: (ExpectedObject.List, ResourceTable?)?.self) { tasks in
            for list in lists {
                tasks.addTask {
                    do {
                        return (list, try await tableIfAllowed(list.type, namespace: list.namespace, labelSelector: labelSelector))
                    } catch TransportError.status {
                        // Skips a type whose API is down, so the table still shows the release's
                        // other objects.
                        return nil
                    }
                }
            }
            return try await tasks.reduce(into: [ExpectedObject.List: ResourceTable?]()) { tables, listed in
                if let listed { tables.updateValue(listed.1, forKey: listed.0) }
            }
        }
        return ResourceTable(expected: expected, tables: tables, onlyLive: labelSelector != nil)
    }
}

/// An object that a release should have, with its type when the cluster serves it.
struct ExpectedObject {
    /// One list request. Objects with the same type and namespace share it.
    struct List: Hashable {
        let type: ResourceType
        let namespace: String?
    }

    let object: InstalledObject
    let ref: ObjectRef?

    var list: List? { ref.map { List(type: $0.type, namespace: $0.namespace) } }
}

extension ResourceTable {
    /// Builds the table of a release's objects. A nil table in `tables` means that the user isn't
    /// allowed to list that type. A missing entry means that the list request failed. When
    /// `onlyLive` is true, the result leaves out objects that aren't in `tables`.
    init(expected: [ExpectedObject], tables: [ExpectedObject.List: ResourceTable?], onlyLive: Bool) {
        var live: [ObjectRef: (row: Row, table: ResourceTable)] = [:]
        for (list, table) in tables {
            guard let table else { continue }
            for row in table.rows { live[ObjectRef(type: list.type, namespace: row.namespace, name: row.name)] = (row, table) }
        }

        let rows = expected.compactMap { item -> Row? in
            let object = item.object
            let found = item.ref.flatMap { live[$0] }
            if onlyLive, found == nil { return nil }
            let status: String = if let found {
                found.table.statusText(found.row) ?? ""
            } else if let list = item.list, let table = tables[list] {
                table == nil ? "No access" : "Missing"
            } else {
                // The type's API may be down, so the object may still exist.
                "Not served"
            }
            let namespace = item.ref.map(\.namespace) ?? object.namespace
            let age = found?.row.created.map { Cell.age(since: $0, now: .now) } ?? .empty
            return Row(
                id: [object.group, object.kind, namespace ?? "", object.name].joined(separator: "/"), name: object.name, namespace: namespace,
                created: found?.row.created, owners: found?.row.owners ?? [],
                cells: [.text(object.name), .text(object.kind), .text(found.flatMap { $0.table.readyText($0.row) } ?? ""), .text(status), .text(age.text)],
                type: item.ref?.type)
        }
        let workloads = ResourceType.releaseWorkloads.map(\.kind)
        func rank(_ row: Row) -> (Int, String, String) {
            let kind = row.cells[1].text
            return (workloads.firstIndex(of: kind) ?? workloads.count, kind, row.name)
        }
        self.init(columns: ["Name", "Kind", "Ready", "Status", "Age"].map { Column(name: $0) }, rows: rows.sorted { rank($0) < rank($1) })
    }

    private func statusText(_ row: Row) -> String? {
        (index(ofColumn: "Status") ?? index(ofColumn: "Phase")).flatMap { row.cells[safe: $0]?.text }
    }

    /// Returns the text of the row's Ready cell, or nil when the type has no Ready column. For a
    /// type with separate Desired and Ready columns, such as DaemonSet, joins the two values as
    /// `2/3`.
    func readyText(_ row: Row) -> String? {
        guard let ready = index(ofColumn: "Ready").flatMap({ row.cells[safe: $0]?.text }) else { return nil }
        guard Int(ready) != nil, let desired = index(ofColumn: "Desired").flatMap({ row.cells[safe: $0]?.text }) else { return ready }
        return "\(ready)/\(desired)"
    }
}
