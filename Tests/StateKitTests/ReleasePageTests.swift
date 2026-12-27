import Foundation
import KubeKit
import Observation
import Synchronization
import Testing
@testable import StateKit

@MainActor
@Suite struct ReleasePageTests {
    let window: WindowModel

    init() async throws {
        let suite = "binnacle-tests-\(UUID().uuidString)"
        let app = AppModel(settings: Settings(defaults: try #require(UserDefaults(suiteName: suite))), source: .demo)
        window = WindowModel(app: app)
        await window.connect(to: try #require(app.initialContext))
        await window.run(command: "helm")
    }

    private func openPage(_ release: String, _ action: WindowAction = .describe) async throws -> ReleaseModel {
        window.selection = try #require(window.rows.first { $0.name == release }).id
        #expect(window.isEnabled(action))
        window.perform(action)
        await window.refreshDetail()
        return try #require(window.releasePage)
    }

    @Test(arguments: [(WindowAction.describe, DetailTab.history), (.events, .values), (.yaml, .manifest)])
    func keysOpenTheReleasesTabs(action: WindowAction, tab: DetailTab) async throws {
        _ = try await openPage("ledger", action)
        #expect(window.detail == tab)
        #expect(window.title(of: action) == tab.rawValue)
        window.detail = nil
        try await until { window.releasePage == nil }
    }

    @Test func historyComparesTheNewestRevisionWithTheOneBefore() async throws {
        let page = try await openPage("ledger")
        #expect(page.revisions.map(\.number) == [7, 6])
        #expect(page.selection == 7)
        #expect(!page.canCompareWithCurrent)
        #expect(page.comparison?.base?.number == 6)
        #expect(page.comparison?.diff?.hunks.joined().contains(.init(.added, "replicas: 4")) == true)
        #expect(page.latest?.values.contains("tag: 1.9.0") == true)
    }

    @Test func showsTheLastChoiceWhenSeveralComparisonsLoad() async throws {
        let page = try await openPage("ledger")
        page.selection = 6
        #expect(page.comparison == nil)
        page.base = .current
        page.part = .manifest
        try await until { page.comparison != nil }
        #expect(page.comparison?.revision.number == 6)
        #expect(page.comparison?.base?.number == 7)
        #expect(page.comparison?.diff?.hunks.joined().contains(.init(.added, "  replicas: 2")) == true)
    }

    @Test func showsOnlyTheMessageForTheOldestRevision() async throws {
        let page = try await openPage("ledger")
        page.selection = 6
        try await until { page.comparison != nil }
        #expect(page.comparison?.base == nil)
        #expect(page.comparison?.message == "Upgrade complete")
    }

    @Test func offersRollbackOnlyForOlderRevisionsOfHelmReleases() async throws {
        let ledger = try await openPage("ledger")
        #expect(ledger.rollbackRefusal(for: ledger.revisions[0]) != nil)
        #expect(ledger.rollbackRefusal(for: ledger.revisions[1]) == nil)
        #expect(ledger.rollbackCommand(to: ledger.revisions[1]).hasPrefix("helm rollback ledger 6 --namespace payments"))

        let relay = try await openPage("webhook-relay")
        #expect(relay.rollbackRefusal(for: relay.revisions[1])?.contains("Flux") == true)
    }

    @Test func refreshingKeepsAnUnchangedComparisonOnScreen() async throws {
        let page = try await openPage("ledger")
        let isCleared = Mutex(false)
        withObservationTracking { _ = page.comparison } onChange: { isCleared.withLock { $0 = true } }
        await window.refreshDetail()
        #expect(window.releasePage === page)
        #expect(isCleared.withLock { $0 } == false)
    }

    @Test func comparesARevisionThatIsDeselectedAndSelectedAgain() async throws {
        let page = try await openPage("ledger")
        page.selection = nil
        #expect(page.comparison == nil)
        page.selection = 7
        try await until { page.comparison?.revision.number == 7 }
    }

    @Test func showsANoticeWhenAFilterRemovesTheOpenRelease() async throws {
        _ = try await openPage("ledger")
        window.filterText = "-l app=none"
        await window.commitFilter()
        try await until { window.detail == nil }
        #expect(window.notice?.contains("ledger is no longer in the table") == true)
    }

    @Test func movingToAnotherRowShowsThatRelease() async throws {
        _ = try await openPage("ledger")
        let page = try await openPage("checkout")
        #expect(page.release.id.name == "checkout")
        #expect(page.problem?.contains("Argo CD") == true)
        #expect(window.detail == .history)
    }

    @Test(arguments: [("checkout", "applications.argoproj.io"), ("webhook-relay", "helmreleases.helm.toolkit.fluxcd.io")])
    func jumpingToAnOwnerShowsTheResourceThatInstallsTheRelease(release: String, type: String) async throws {
        window.selection = try #require(window.rows.first { $0.name == release }).id
        #expect(window.isEnabled(.jumpToOwner))
        await window.jumpToOwner()
        #expect(window.currentType?.id == type)
        #expect(window.rows.map(\.name) == [release])
        await window.leaveScopes(keeping: 0)
        #expect(window.selectedRow?.name == release)
    }
}
