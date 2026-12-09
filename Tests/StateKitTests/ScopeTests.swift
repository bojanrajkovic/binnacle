import Foundation
import KubeKit
import Testing
@testable import StateKit

/// Opening an owner's row to show what it owns, and leaving again.
@MainActor
@Suite struct ScopeTests {
    let window: WindowModel

    init() async throws {
        let suite = "binnacle-tests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        let app = AppModel(settings: Settings(defaults: defaults), demo: true)
        window = WindowModel(app: app)
        await window.connect(to: try #require(app.initialContext))
    }

    /// Shows a type and selects the named row.
    func select(_ name: String, in command: String) async throws {
        await window.run(command: command)
        window.selection = try #require(window.rows.first { $0.name == name }).id
    }

    @Test func aDeploymentOpensItsPods() async throws {
        try await select("checkout-api", in: "deploy")
        #expect(window.selectedChildKind == .pods)
        await window.openChildren()

        #expect(window.currentType?.id == "pods")
        #expect(window.rows.map(\.name) == ["checkout-api-7d9f8b6c4-m8wzn", "checkout-api-7d9f8b6c4-q4tjr", "checkout-api-7d9f8b6c4-x2kqp"])
        #expect(window.scopes.map(\.origin.name) == ["checkout-api"])
        #expect(window.sidebarDestination == .resource(try #require(ResourceType.named("deploy", in: window.types))))
        #expect(window.selection == window.rows.first?.id)
    }

    @Test func leavingRestoresTheOwnersTable() async throws {
        try await select("checkout-worker", in: "deploy")
        window.filterText = "checkout"
        window.sort = TableSort(column: "Name", ascending: false)
        await window.openChildren()
        #expect(window.filterText.isEmpty)
        #expect(window.sort == nil)

        await window.leaveScopes(keeping: 0)
        #expect(window.scopes.isEmpty)
        #expect(window.currentType?.id == "deployments.apps")
        #expect(window.selectedRow?.name == "checkout-worker")
        #expect(window.filterText == "checkout")
        #expect(window.sort == TableSort(column: "Name", ascending: false))
    }

    @Test func aCronJobOpensItsJobsAndAJobOpensItsPods() async throws {
        try await select("checkout-settlement-reconciler-backfill", in: "cj")
        #expect(window.selectedChildKind == .jobs)
        await window.openChildren()
        #expect(window.currentType?.kind == "Job")
        #expect(window.rows.map(\.name) == ["checkout-settlement-reconciler-backfill-28891440"])

        await window.openChildren()
        #expect(window.currentType?.id == "pods")
        #expect(window.rows.map(\.name) == ["checkout-settlement-reconciler-backfill-28891440-lp9sx"])
        #expect(window.scopes.map(\.parentType.kind) == ["CronJob", "Job"])

        await window.leaveScopes(keeping: 1)
        #expect(window.currentType?.kind == "Job")
        await window.leaveScopes(keeping: 0)
        #expect(window.currentType?.kind == "CronJob")
        #expect(window.selectedRow?.name == "checkout-settlement-reconciler-backfill")
    }

    @Test func aNodeOpensItsPodsInEveryNamespace() async throws {
        try await select("ip-10-0-3-17", in: "nodes")
        await window.openChildren()
        #expect(window.rows.map(\.name) == ["checkout-api-7d9f8b6c4-x2kqp", "checkout-worker-5c6d7f9b8-zk7pl", "ledger-1", "webhook-relay-2"])
        #expect(window.listNamespace == nil)
        #expect(window.showsNamespaceColumn)
        // The namespace picker keeps its choice.
        #expect(window.namespace == .named("payments"))
    }

    @Test func aPodJumpsToItsReplicaSetAndThenItsDeployment() async throws {
        try await select("checkout-api-7d9f8b6c4-q4tjr", in: "pods")
        window.filterText = "checkout-api"
        await window.jumpToOwner()
        #expect(window.currentType?.kind == "ReplicaSet")
        #expect(window.rows.map(\.name) == ["checkout-api-7d9f8b6c4"])
        #expect(window.scopes.last?.children.fieldSelector == "metadata.name=checkout-api-7d9f8b6c4")
        #expect(window.listNamespace == "payments")

        await window.jumpToOwner()
        #expect(window.currentType?.kind == "Deployment")
        #expect(window.rows.map(\.name) == ["checkout-api"])
        #expect(window.scopes.map(\.origin.name) == ["checkout-api-7d9f8b6c4-q4tjr", "checkout-api-7d9f8b6c4"])

        await window.leaveScopes(keeping: 0)
        #expect(window.currentType?.id == "pods")
        #expect(window.selectedRow?.name == "checkout-api-7d9f8b6c4-q4tjr")
        #expect(window.filterText == "checkout-api")
    }

    @Test func aJumpDoesNotReportItsOriginDeleted() async throws {
        try await select("checkout-api-7d9f8b6c4-q4tjr", in: "pods")
        let pod = try #require(window.selectedRef)
        await window.jumpToOwner()
        #expect(window.scopes.last?.entry == .owner(OwnerReference(
            apiVersion: "apps/v1", kind: "ReplicaSet", name: "checkout-api-7d9f8b6c4", uid: "replicaset-checkout-api-7d9f8b6c4", controller: true)))
        // A rollout replaces the pod, and the ReplicaSet on screen is still there.
        try await #require(window.activeCluster).delete(pod)
        await window.reload()
        try await Task.sleep(for: .milliseconds(100))
        #expect(window.notice == nil)
        #expect(window.scopes.last?.originDeleted == false)
    }

    @Test func aRowWithoutAnOwnerDoesNotJump() async throws {
        try await select("checkout-api", in: "deploy")
        #expect(window.selectedOwners.isEmpty)
        #expect(!window.isEnabled(.jumpToOwner))
        await window.jumpToOwner()
        #expect(window.scopes.isEmpty)
        #expect(window.currentType?.kind == "Deployment")
    }

    @Test func jumpingWithSeveralOwnersOpensThePaletteOnOwner() async throws {
        try await select("checkout-config", in: "cm")
        await window.jumpToOwner()
        #expect(window.scopes.isEmpty)
        #expect(window.commandText == "owner ")
        #expect(window.completions(for: "owner ").map(\.id) == ["owner:deployment-checkout-worker", "owner:deployment-checkout-api"])
    }

    @Test func theOwnerCommandJumpsToTheNamedOwner() async throws {
        try await select("checkout-config", in: "cm")
        await window.submitCommand("owner deployment/CHECKOUT-WORKER")
        #expect(window.currentType?.kind == "Deployment")
        #expect(window.rows.map(\.name) == ["checkout-worker"])
        #expect(window.notice == nil)

        await window.leaveScopes(keeping: 0)
        #expect(window.currentType?.kind == "ConfigMap")
        #expect(window.selectedRow?.name == "checkout-config")
    }

    @Test func theOwnerCommandSetsANoticeForAnUnknownOwnerOrAMissingName() async throws {
        try await select("checkout-config", in: "cm")
        await window.run(command: "owner Deployment/ledger")
        #expect(window.notice == "The selected row has no owner called Deployment/ledger.")
        await window.run(command: "owner")
        #expect(window.notice == "Pick an owner: owner <Kind>/<name>.")
        #expect(window.scopes.isEmpty)
    }

    @Test func aBareOwnerCommandJumpsToTheOnlyOwner() async throws {
        try await select("checkout-api-7d9f8b6c4-q4tjr", in: "pods")
        await window.run(command: "owner")
        #expect(window.currentType?.kind == "ReplicaSet")
    }

    @Test func returnOpensDescribeOnARowWithNothingToOpen() {
        #expect(window.selectedChildKind == nil)
        window.perform(.open)
        #expect(window.detail == .describe)
        #expect(window.scopes.isEmpty)
    }

    @Test func aScopeDoesNotChangeTheCount() async throws {
        await window.refreshCounts()
        try await select("checkout-api", in: "deploy")
        await window.openChildren()
        #expect(window.counts["pods"]?.rows == 14)
    }

    @Test func chipsCombineWithTheScope() async throws {
        try await select("checkout-api", in: "deploy")
        await window.openChildren()
        await window.setLabelChips([LabelChip("app=webhook-relay")])
        #expect(window.rows.isEmpty)
        #expect(window.scopes.count == 1)
    }

    @Test func aDeletedOwnerKeepsTheScopeAndShowsANotice() async throws {
        try await select("checkout-api", in: "deploy")
        let owner = try #require(window.selectedRef)
        await window.openChildren()
        try await #require(window.activeCluster).delete(owner)
        await window.reload()
        try await until { window.scopes.last?.originDeleted == true }
        #expect(window.notice == "\(owner.title) was deleted.")
        #expect(window.currentType?.id == "pods")
    }

    @Test(arguments: ["pods", "deploy"])
    func goingToATypeLeavesEveryScope(command: String) async throws {
        try await select("checkout-api", in: "deploy")
        await window.openChildren()
        await window.run(command: command)
        #expect(window.scopes.isEmpty)
        #expect(window.sidebarDestination == window.destination)
    }

    @Test func changingTheNamespaceReturnsToTheFirstType() async throws {
        try await select("checkout-api", in: "deploy")
        await window.openChildren()
        await window.setNamespace(.all)
        #expect(window.scopes.isEmpty)
        #expect(window.currentType?.id == "deployments.apps")
    }

    @Test func jumpingDoesNothingOnADetailPage() async throws {
        try await select("checkout-api-7d9f8b6c4-q4tjr", in: "pods")
        #expect(window.isEnabled(.jumpToOwner))
        window.detail = .describe
        window.perform(.jumpToOwner)
        try await Task.sleep(for: .milliseconds(50))
        #expect(window.detail == .describe)
        #expect(window.scopes.isEmpty)
    }

    @Test func openIsDisabledOnADetailPage() {
        #expect(window.isEnabled(.open))
        window.detail = .yaml
        #expect(!window.isEnabled(.open))
    }

    @Test func upIsEnabledOnlyInsideAScope() async throws {
        #expect(!window.isEnabled(.up))
        try await select("checkout-api", in: "deploy")
        await window.openChildren()
        #expect(window.isEnabled(.up))
    }
}

/// Waits up to a second for a background task to make the condition true.
@MainActor private func until(_ condition: () -> Bool) async throws {
    for _ in 0..<100 where !condition() {
        try await Task.sleep(for: .milliseconds(10))
    }
    #expect(condition())
}
