import Foundation
import KubeKit
import Testing
@testable import StateKit

@MainActor
@Suite struct ReleaseListTests {
    let window: WindowModel

    init() async throws {
        let suite = "binnacle-tests-\(UUID().uuidString)"
        let app = AppModel(settings: Settings(defaults: try #require(UserDefaults(suiteName: suite))), source: .demo)
        window = WindowModel(app: app)
        await window.connect(to: try #require(app.initialContext))
    }

    private func cell(_ release: String, _ column: String) -> String? {
        guard let index = window.table.index(ofColumn: column) else { return nil }
        return window.table.rows.first { $0.name == release }?.cells[index].text
    }

    @Test func helmListsEveryRelease() async {
        window.filterText = "checkout-api"
        await window.run(command: "helm")
        #expect(window.rows.map(\.name) == ["checkout", "ledger", "pgbouncer", "platform-crds", "webhook-relay"])
        #expect(cell("checkout", "Ready") == "2/3")
        #expect(cell("ledger", "Revision") == "7")
        #expect(cell("webhook-relay", "Status") == "failed")
    }

    @Test(arguments: [("flux", "webhook-relay"), ("argocd payments", "checkout")])
    func aToolsCommandShowsOnlyItsReleases(command: String, release: String) async {
        await window.run(command: command)
        #expect(window.rows.map(\.name) == [release])
    }

    @Test func leavingTheListClearsOnlyTheCommandsFilter() async {
        await window.run(command: "flux")
        await window.run(command: "pods")
        #expect(window.filterText.isEmpty)

        await window.run(command: "flux")
        await window.run(command: "ctx staging")
        #expect(window.filterText.isEmpty)

        await window.run(command: "helm")
        window.filterText = "ledger"
        await window.run(command: "pods")
        #expect(window.filterText == "ledger")
    }

    @Test func readsAChartFromTheRecordWhenNoLabelNamesIt() async throws {
        await window.run(command: "helm")
        for _ in 0..<100 where cell("platform-crds", "Chart") != "platform-crds-0.14.0" { try await Task.sleep(for: .milliseconds(10)) }
        #expect(cell("platform-crds", "Chart") == "platform-crds-0.14.0")
        #expect(cell("pgbouncer", "Chart") == "pgbouncer-1.8.2")
    }

    private func open(_ release: String) async throws {
        await window.run(command: "helm")
        window.selection = try #require(window.rows.first { $0.name == release }).id
        #expect(window.openTitle(for: window.selectedRow) == "Objects")
        await window.openRelease()
    }

    @Test func returnShowsAHelmReleasesObjects() async throws {
        try await open("webhook-relay")
        #expect(window.rows.map(\.name) == ["webhook-relay", "webhook-relay-tls", "webhook-relay-routes", "webhook-relay"])
        #expect(cell("webhook-relay-routes", "Status") == "Missing")
        #expect(window.sidebarDestination == .resource(.managedRelease))
    }

    @Test func returnShowsAnArgoReleasesObjects() async throws {
        try await open("checkout")
        #expect(window.rows.count == 8)
        #expect(cell("checkout-tls", "Kind") == "Certificate")
    }

    @Test func actionsUseTheSelectedObjectsType() async throws {
        try await open("checkout")
        #expect(window.selectedRef?.type.id == "deployments.apps")
        #expect(window.isEnabled(.logs))
        await window.openChildren()
        #expect(window.currentType?.id == "pods")
        #expect(window.rows.allSatisfy { $0.name.hasPrefix("checkout-api") })

        await window.leaveScopes(keeping: 1)
        #expect(window.currentType == .releaseObject)
        #expect(window.selectedRow?.name == "checkout-api")
        window.selection = window.rows.first { $0.name == "checkout-config" }?.id
        #expect(!window.isEnabled(.logs))
    }

    @Test func aReleaseHasNoObjectToActOn() async {
        await window.run(command: "helm")
        #expect(window.selectedRow != nil)
        #expect(window.selectedRef == nil)
        window.perform(.logs)
        #expect(window.detail != .logs)
        #expect(!window.isEnabled(.delete))
    }

    @Test func returnRunsAReleaseCommandAsTyped() {
        #expect(window.commandLine(for: "helm") == "helm")
        #expect(window.commandLine(for: "argo") == "argocd")
        #expect(window.commandLine(for: "flux payments") == "flux payments")
    }
}
