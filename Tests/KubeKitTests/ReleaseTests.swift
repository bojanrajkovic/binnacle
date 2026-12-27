import Foundation
import Testing
@testable import KubeKit

private let deployments = ResourceType(
    group: "apps", version: "v1", resource: "deployments", kind: "Deployment", namespaced: true)

extension Release {
    /// Groups rows as if every table listed Deployments.
    fileprivate static func groupingDeployments(workloads: [ResourceTable], records: ResourceTable, includesRecordOnly: Bool = true) -> [Release] {
        grouping(workloads: workloads.map { (deployments, $0) }, records: records, includesRecordOnly: includesRecordOnly)
    }
}

@Suite struct ReleaseGroupingTests {
    private func workload(
        _ name: String, namespace: String = "payments", ready: String = "1/1", owners: [OwnerReference] = [], tags: [String: String]
    ) -> ResourceTable.Row {
        ResourceTable.Row(
            id: "\(namespace)/\(name)", name: name, namespace: namespace, created: nil, owners: owners,
            cells: [.text(name), .text(ready)], tags: tags)
    }

    private func table(_ rows: ResourceTable.Row...) -> ResourceTable {
        ResourceTable(columns: [.init(name: "Name"), .init(name: "Ready")], rows: rows)
    }

    private func record(_ release: String, _ version: Int, _ status: String) -> ResourceTable.Row {
        ResourceTable.Row(
            id: "\(release).v\(version)", name: "sh.helm.release.v1.\(release).v\(version)", namespace: "payments", created: nil, owners: [],
            cells: [], tags: ["owner": "helm", "name": release, "version": "\(version)", "status": status, "modifiedAt": "1000"])
    }

    private func records(_ rows: ResourceTable.Row...) -> ResourceTable {
        ResourceTable(columns: [], rows: rows)
    }

    @Test func readsAReleaseFromRecordedResponses() throws {
        let deployments = try ResourceTable(json: fixture("release-deployments-table"))
        let secrets = try ResourceTable(json: fixture("release-records-table"))

        let release = try #require(Release.groupingDeployments(workloads: [deployments], records: secrets).first)

        #expect(release.id == Release.ID(namespace: "payments", name: "ledger"))
        #expect(release.manager == .helm)
        #expect(release.chart == "ledger-1.9.0")
        #expect(release.ready == Release.ReadyCount(ready: 1, wanted: 1))
        guard case .latest(let revision) = release.history else { Issue.record("no revision"); return }
        #expect(revision.number == 3)
        #expect(revision.status == "failed")
        #expect(revision.record.name == "sh.helm.release.v1.ledger.v3")
    }

    @Test func comparesRevisionsAsNumbers() {
        let releases = Release.groupingDeployments(workloads: [], records: records(record("ledger", 10, "deployed"), record("ledger", 9, "superseded")))
        guard case .latest(let revision) = releases.first?.history else { Issue.record("no revision"); return }
        #expect(revision.number == 10)
    }

    @Test func countsReadyWorkloads() {
        let tags = ["helm.sh/chart": "checkout-2.4.1", "app.kubernetes.io/instance": "checkout"]
        let releases = Release.groupingDeployments(
            workloads: [table(workload("api", ready: "3/3", tags: tags), workload("web", ready: "0/2", tags: tags))], records: .empty)
        #expect(releases.map(\.ready) == [Release.ReadyCount(ready: 1, wanted: 2)])
    }

    @Test func readsReadinessFromDaemonSetColumns() {
        let row = ResourceTable.Row(
            id: "agent", name: "agent", namespace: "payments", created: nil, owners: [], cells: [.number(3), .number(2)],
            tags: ["helm.sh/chart": "agent-1.0.0", "release": "agent"])
        let daemonSets = ResourceTable(columns: [.init(name: "Desired"), .init(name: "Ready")], rows: [row])
        #expect(Release.groupingDeployments(workloads: [daemonSets], records: .empty).first?.ready == Release.ReadyCount(ready: 0, wanted: 1))
    }

    @Test func namesFluxAsTheManager() {
        let row = workload("relay", tags: ["meta.helm.sh/release-name": "relay", "helm.toolkit.fluxcd.io/name": "relay"])
        let release = Release.groupingDeployments(workloads: [table(row)], records: records(record("relay", 2, "deployed"))).first
        #expect(release?.manager == .flux)
        #expect(release?.history != Release.History.none)
    }

    @Test func findsFluxRecordsInTheHelmReleasesNamespace() {
        let row = workload("relay", namespace: "ingress", tags: [
            "meta.helm.sh/release-name": "relay", "meta.helm.sh/release-namespace": "ingress",
            "helm.toolkit.fluxcd.io/name": "relay", "helm.toolkit.fluxcd.io/namespace": "payments",
        ])
        let releases = Release.groupingDeployments(workloads: [table(row)], records: records(record("relay", 2, "deployed")))
        #expect(releases.map(\.id) == [Release.ID(namespace: "ingress", name: "relay")])
        #expect(releases.first?.history != Release.History.none)
    }

    @Test func leavesOutRecordOnlyReleasesWhenAsked() {
        let cronJobs = ResourceTable(columns: [.init(name: "Name")], rows: [workload("backup", tags: ["meta.helm.sh/release-name": "backup"])])
        let releases = Release.groupingDeployments(workloads: [cronJobs], records: records(record("crds", 1, "deployed")), includesRecordOnly: false)
        #expect(releases.map(\.id.name) == ["backup"])
    }

    @Test func doesNotReportASubchartAsTheReleasesOwnChart() {
        let releases = Release.groupingDeployments(
            workloads: [table(
                workload("web", tags: ["meta.helm.sh/release-name": "shop"]),
                workload("cache", tags: ["meta.helm.sh/release-name": "shop", "helm.sh/chart": "redis-18.0.0"]))],
            records: .empty)
        #expect(releases.first?.chart == nil)
    }

    @Test(arguments: ["checkout:apps/Deployment:payments/api", "teams_checkout:apps/Deployment:payments/api"])
    func namesAnArgoReleaseAfterItsApplication(trackingID: String) {
        let row = workload("api", tags: ["helm.sh/chart": "checkout-2.4.1", "argocd.argoproj.io/tracking-id": trackingID])
        let release = Release.groupingDeployments(workloads: [table(row)], records: .empty).first
        #expect(release?.id.name == "checkout")
        #expect(release?.manager == .argoCD)
    }

    @Test func mergesHelmRecordsIntoTheArgoReleaseThatTookOver() {
        let row = workload("api", tags: [
            "helm.sh/chart": "checkout-2.4.1", "meta.helm.sh/release-name": "shop", "argocd.argoproj.io/tracking-id": "checkout:apps/Deployment:payments/api",
        ])
        let releases = Release.groupingDeployments(workloads: [table(row)], records: records(record("shop", 4, "failed")))
        #expect(releases.map(\.id.name) == ["checkout"])
        #expect(releases.first?.history == .outdated)
    }

    @Test func readsTheApplicationNamespaceFromAnyTrackingID() {
        let tags = ["helm.sh/chart": "shop-1.0.0", "app.kubernetes.io/instance": "shop"]
        let tracked = workload("api", tags: tags.merging(["argocd.argoproj.io/tracking-id": "teams_shop:apps/Deployment:payments/api"]) { $1 })
        let releases = Release.groupingDeployments(workloads: [table(tracked, workload("worker", tags: tags))], records: .empty)
        #expect(releases.map(\.source?.namespace) == ["teams"])
    }

    @Test func takesTheSourceFromTheToolThatManagesTheRelease() {
        let tags = ["helm.sh/chart": "shop-1.0.0", "app.kubernetes.io/instance": "shop"]
        let flux = workload("api", tags: tags.merging(["helm.toolkit.fluxcd.io/name": "shop", "helm.toolkit.fluxcd.io/namespace": "flux-system"]) { $1 })
        let argo = workload("worker", tags: tags.merging(["argocd.argoproj.io/tracking-id": "shop:apps/Deployment:payments/worker"]) { $1 })
        let release = Release.groupingDeployments(workloads: [table(flux, argo)], records: .empty).first
        #expect(release?.manager == .argoCD)
        #expect(release?.source?.object.kind == "Application")
        #expect(release?.source?.namespace == nil)
    }

    @Test func listsAReleaseThatHasOnlyRecords() {
        let releases = Release.groupingDeployments(workloads: [], records: records(record("crds", 1, "deployed"), record("gone", 2, "uninstalled")))
        #expect(releases.map(\.id.name) == ["crds"])
        #expect(releases.first?.ready == nil)
    }

    @Test func skipsWorkloadsThatDidNotComeFromAChart() {
        let owner = OwnerReference(apiVersion: "example.com/v1", kind: "Database", name: "ledger-db", uid: "1", controller: true)
        let releases = Release.groupingDeployments(
            workloads: [table(
                workload("plain", tags: ["app.kubernetes.io/instance": "plain"]),
                workload("ledger-db", owners: [owner], tags: ["helm.sh/chart": "ledger-1.9.0", "app.kubernetes.io/instance": "ledger"]))],
            records: .empty)
        #expect(releases.isEmpty)
    }

    @Test func picksTheReleasesOwnChartOverItsSubcharts() {
        let releases = Release.groupingDeployments(
            workloads: [table(
                workload("cache", tags: ["helm.sh/chart": "redis-18.0.0", "release": "cert-tools"]),
                workload("api", tags: ["helm.sh/chart": "cert-tools-v1.18.2_build.4", "release": "cert-tools"]))],
            records: .empty)
        #expect(releases.first?.chart == "cert-tools-v1.18.2+build.4")
    }
}

@Suite struct ReleaseTableTests {
    private func table(_ history: Release.History, charts: Set<String>, recordCharts: [ReleaseRevision: String] = [:]) -> [String] {
        let release = Release(
            id: .init(namespace: "payments", name: "ledger"), manager: .helm, charts: charts, hasUnlabeledWorkload: charts.isEmpty, ready: nil, history: history,
            workloads: [], source: nil)
        return ReleaseList(releases: [release], problem: nil)
            .table(recordCharts: recordCharts, now: Date(timeIntervalSince1970: 1000 + 6 * 86400)).rows[0].cells.map(\.text)
    }

    private let record = ObjectRef(type: .secret, namespace: "payments", name: "sh.helm.release.v1.ledger.v7")
    private var revision: ReleaseRevision {
        ReleaseRevision(number: 7, status: "deployed", updated: Date(timeIntervalSince1970: 1000), record: record)
    }

    @Test func showsTheChartFromTheRecordWhenLabelsDoNotNameIt() {
        #expect(table(.latest(revision), charts: [], recordCharts: [revision: "ledger-1.9.0"]) == ["ledger", "", "deployed", "ledger-1.9.0", "Helm", "7", "6d"])
    }

    @Test func showsTheChartCountWhenTheReleasesOwnChartIsUnknown() {
        #expect(table(.none, charts: ["redis-18.0.0", "nginx-1.0.0"])[3] == "2 charts")
    }

    @Test func marksAnOutdatedRecord() {
        #expect(table(.outdated, charts: ["ledger-1.9.0"])[2] == "old record")
    }
}

@Suite struct HelmRecordTests {
    @Test func readsTheChartFromARecordedSecret() throws {
        #expect(try HelmRecord(secret: JSONValue(json: fixture("release-record"))).chart == "ledger-1.9.0")
    }

    @Test func readsARecordThatIsNotZipped() throws {
        let json = Data(#"{"chart":{"metadata":{"name":"ledger","version":"0.1.0"}}}"#.utf8)
        let stored = Data(json.base64EncodedString().utf8).base64EncodedString()
        let secret = try JSONValue(json: Data(#"{"data":{"release":"\#(stored)"}}"#.utf8))
        #expect(try HelmRecord(secret: secret).chart == "ledger-0.1.0")
    }

    @Test(arguments: ["", "bm90IGJhc2U2NCE=", "SDRzSUFBQUFBQUFB"])
    func rejectsUnreadableData(stored: String) throws {
        let secret = try JSONValue(json: Data(#"{"data":{"release":"\#(stored)"}}"#.utf8))
        #expect(throws: (any Error).self) { try HelmRecord(secret: secret) }
    }
}
