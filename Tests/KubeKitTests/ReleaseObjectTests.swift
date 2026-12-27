import Foundation
import Testing
@testable import KubeKit

@Suite struct InstalledObjectTests {
    @Test func readsTheObjectsInARecordedManifest() throws {
        let record = try HelmRecord(secret: JSONValue(json: fixture("release-record")))
        #expect(InstalledObject.inManifest(record.manifest).objects == [
            InstalledObject(group: "", kind: "ConfigMap", namespace: nil, name: "ledger-config"),
            InstalledObject(group: "", kind: "Service", namespace: nil, name: "ledger"),
            InstalledObject(group: "apps", kind: "Deployment", namespace: nil, name: "ledger"),
        ])
    }

    @Test func readsListsAndSkipsEmptyDocuments() {
        let manifest = """
            ---
            # Source: only a comment
            ---
            apiVersion: v1
            kind: List
            items:
            - {apiVersion: v1, kind: Secret, metadata: {name: keys, namespace: vault}}
            """
        let (objects, unreadable) = InstalledObject.inManifest(manifest)
        #expect(objects == [InstalledObject(group: "", kind: "Secret", namespace: "vault", name: "keys")])
        #expect(unreadable == 0)
    }

    @Test func skipsOnlyTheDocumentThatRepeatsAKey() {
        let manifest = """
            kind: Service
            metadata: {name: api, labels: {app: api, app: api}}
            ---
            kind: ConfigMap
            metadata: {name: config, namespace: ""}
            """
        let (objects, unreadable) = InstalledObject.inManifest(manifest)
        #expect(objects == [InstalledObject(group: "", kind: "ConfigMap", namespace: nil, name: "config")])
        #expect(unreadable == 1)
    }

    @Test func skipsAnApplicationsHooks() throws {
        let application = try JSONValue(json: Data("""
            {"status":{"resources":[
              {"group":"apps","kind":"Deployment","namespace":"payments","name":"api"},
              {"group":"batch","kind":"Job","namespace":"payments","name":"migrate","hook":true},
              {"kind":"Namespace","name":"payments"}]}}
            """.utf8))
        #expect(InstalledObject.inApplication(application).map(\.name) == ["api", "payments"])
    }
}

@Suite struct ReleaseObjectTableTests {
    private let services = ResourceType(group: "", version: "v1", resource: "services", kind: "Service", namespaced: true)
    private let daemonSets = ResourceType(group: "apps", version: "v1", resource: "daemonsets", kind: "DaemonSet", namespaced: true)

    private func expected(_ type: ResourceType, _ name: String) -> ExpectedObject {
        let ref = ObjectRef(type: type, namespace: "payments", name: name)
        return ExpectedObject(object: InstalledObject(ref), ref: ref)
    }

    private func list(_ type: ResourceType) -> ExpectedObject.List { .init(type: type, namespace: "payments") }

    private func live(_ name: String, _ cells: [String: ResourceTable.Cell]) -> ResourceTable {
        let columns = cells.keys.sorted()
        return ResourceTable(
            columns: columns.map { .init(name: $0) },
            rows: [.init(id: name, name: name, namespace: "payments", created: nil, owners: [], cells: columns.map { cells[$0]! })])
    }

    private func status(_ table: ResourceTable, _ row: Int) -> String { table.rows[row].cells[3].text }

    @Test func showsDifferentStatusesForMissingAndForbiddenObjects() {
        let secrets = ResourceType.secret
        let table = ResourceTable(
            expected: [expected(services, "api"), expected(secrets, "keys")],
            tables: [list(services): ResourceTable.empty, list(secrets): nil], onlyLive: false)
        #expect(table.rows.map(\.name) == ["keys", "api"])
        #expect(status(table, 0) == "No access")
        #expect(Health(row: table.rows[0], in: table) == .unknown)
        #expect(status(table, 1) == "Missing")
        #expect(Health(row: table.rows[1], in: table) == .failing)
    }

    @Test func putsWorkloadsFirstAndJoinsADaemonSetsCounts() {
        let table = ResourceTable(
            expected: [expected(services, "api"), expected(daemonSets, "agent")],
            tables: [list(services): live("api", ["Type": .text("ClusterIP")]), list(daemonSets): live("agent", ["Desired": .number(3), "Ready": .number(2)])],
            onlyLive: false)
        #expect(table.rows.map(\.type) == [daemonSets, services])
        #expect(table.rows[0].cells[2].text == "2/3")
        #expect(Health(row: table.rows[0], in: table) == .pending)
        #expect(Health(row: table.rows[1], in: table) == .unknown)
    }

    @Test func aLabelSelectorLeavesOutObjectsThatDoNotMatch() {
        let table = ResourceTable(expected: [expected(services, "api")], tables: [list(services): ResourceTable.empty], onlyLive: true)
        #expect(table.rows.isEmpty)
    }

    @Test func showsNotServedWhenTheListRequestFails() {
        let table = ResourceTable(expected: [expected(services, "api")], tables: [:], onlyLive: false)
        #expect(status(table, 0) == "Not served")
        #expect(table.rows[0].type == services)
    }

    @Test func aRowHasNoTypeWhenTheClusterDoesNotServeItsKind() {
        let object = InstalledObject(group: "example.com", kind: "Widget", namespace: nil, name: "w")
        let table = ResourceTable(expected: [ExpectedObject(object: object, ref: nil)], tables: [:], onlyLive: false)
        #expect(status(table, 0) == "Not served")
        #expect(table.rows[0].type == nil)
    }
}
