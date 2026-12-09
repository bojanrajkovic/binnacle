import Foundation
import Testing
@testable import KubeKit

@Suite struct ChildrenTests {
    let types = DemoCluster.types

    func type(_ resource: String) throws -> ResourceType {
        try #require(types.first { $0.resource == resource && $0.group != Metrics.group })
    }

    func row(_ cells: [String] = ["x"], owners: [String] = []) -> ResourceTable.Row {
        let owners = owners.map { OwnerReference(apiVersion: "batch/v1", kind: "CronJob", name: "cron", uid: $0, controller: true) }
        return ResourceTable.Row(id: cells[0], name: cells[0], namespace: "payments", created: nil, owners: owners, cells: cells.map(ResourceTable.Cell.text))
    }

    @Test(arguments: [
        ("deployments", ChildKind?.some(.pods)), ("statefulsets", .pods), ("daemonsets", .pods), ("jobs", .pods),
        ("nodes", .pods), ("cronjobs", .jobs), ("configmaps", nil), ("pods", nil),
    ])
    func ownersOpenTheirChildren(resource: String, kind: ChildKind?) throws {
        #expect(ChildKind(of: try type(resource), row: row(), in: .empty) == kind)
    }

    @Test func aServiceWithoutASelectorOpensDescribe() throws {
        let table = ResourceTable(columns: ["Name", "Selector"].map { ResourceTable.Column(name: $0) }, rows: [])
        let services = try type("services")
        #expect(ChildKind(of: services, row: row(["ledger", "app=ledger"]), in: table) == .pods)
        #expect(ChildKind(of: services, row: row(["external-db", "<none>"]), in: table) == nil)
    }

    @Test func aWorkloadListsItsPodsBySelectorInItsNamespace() throws {
        let ref = ObjectRef(type: try type("deployments"), namespace: "payments", name: "checkout-api")
        let object = try JSONValue(json: Data(DemoCluster.objectJSON(name: "checkout-api", kind: "Deployment").utf8))
        let list = try #require(ChildList(of: ref, object: object, kind: .pods, types: types))
        #expect(list.type.isPod)
        #expect(list.namespace == "payments")
        #expect(list.labelSelector == "app=checkout-api")
        #expect(list.fieldSelector == nil)
    }

    @Test func aNodeListsItsPodsInEveryNamespace() throws {
        let ref = ObjectRef(type: try type("nodes"), namespace: nil, name: "ip-10-0-1-42")
        let list = try #require(ChildList(of: ref, object: try JSONValue(json: Data("{}".utf8)), kind: .pods, types: types))
        #expect(list.namespace == nil)
        #expect(list.fieldSelector == "spec.nodeName=ip-10-0-1-42")
        #expect(list.labelSelector == nil)
    }

    @Test func aCronJobKeepsTheJobsItOwns() throws {
        let ref = ObjectRef(type: try type("cronjobs"), namespace: "payments", name: "nightly")
        let object = try JSONValue(json: Data(#"{"metadata":{"uid":"cj-1"}}"#.utf8))
        let list = try #require(ChildList(of: ref, object: object, kind: .jobs, types: types))
        #expect(list.type.kind == "Job")
        #expect(list.labelSelector == nil && list.fieldSelector == nil)
        #expect(list.contains(row(owners: ["cj-1"])))
        #expect(!list.contains(row(owners: ["cj-2"])))
        #expect(!list.contains(row()))
    }

    @Test func anOwnerWithoutASelectorHasNoList() throws {
        let ref = ObjectRef(type: try type("services"), namespace: "payments", name: "external-db")
        let object = try JSONValue(json: Data(#"{"spec":{"type":"ExternalName"}}"#.utf8))
        #expect(ChildList(of: ref, object: object, kind: .pods, types: types) == nil)
    }

    @Test func aClusterWithoutTheChildTypeHasNoList() throws {
        let ref = ObjectRef(type: try type("nodes"), namespace: nil, name: "ip-10-0-1-42")
        #expect(ChildList(of: ref, object: try JSONValue(json: Data("{}".utf8)), kind: .pods, types: []) == nil)
    }

    @Test func theDemoClusterAppliesFieldSelectorsAndSetsOwners() async throws {
        let cluster = DemoCluster()
        let onNode = try await cluster.table(try type("pods"), namespace: "payments", labelSelector: nil, fieldSelector: "spec.nodeName=ip-10-0-2-8")
        #expect(onNode.rows.map(\.name) == [
            "checkout-api-7d9f8b6c4-q4tjr", "checkout-settlement-reconciler-backfill-28891440-lp9sx", "checkout-cache-1", "webhook-relay-1",
        ])
        let jobs = try await cluster.table(try type("jobs"), namespace: "payments", labelSelector: nil, fieldSelector: nil)
        let cronJob = try await cluster.object(ObjectRef(type: try type("cronjobs"), namespace: "payments", name: "checkout-settlement-reconciler-backfill"))
        #expect(jobs.rows.first?.owners.map(\.uid) == [try #require(cronJob.metadata.uid.string)])
    }
}
