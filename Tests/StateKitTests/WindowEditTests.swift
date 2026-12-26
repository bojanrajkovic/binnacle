import Foundation
import KubeKit
import Testing
@testable import StateKit

/// Starting an edit in a window, and every way to leave one.
@MainActor
@Suite struct WindowEditTests {
    let settings: Settings
    let window: WindowModel

    init() async throws {
        let suite = "binnacle-tests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        settings = Settings(defaults: defaults)
        let app = AppModel(settings: settings, source: .demo)
        window = WindowModel(app: app)
        await window.connect(to: try #require(app.initialContext))
        await window.run(command: "deploy")
    }

    private func editWithChanges() async throws -> EditModel {
        await window.startEdit()
        let edit = try #require(window.edit)
        edit.draft.replace("cpu: 250m", with: "cpu: 500m")
        return edit
    }

    @Test func editingOpensTheYAMLTabWithTheObjectsYAML() async throws {
        await window.startEdit()
        #expect(window.detail == .yaml)
        #expect(window.edit?.target == window.selectedRef)
        #expect(window.edit?.draft.contains("name: checkout-api") == true)
        #expect(!window.isEnabled(.edit))
    }

    @Test func readOnlyContextsAndTypesWithoutTheUpdateVerbDisableEditing() async throws {
        settings.setReadOnly(true, context: "prod-us-east")
        #expect(!window.isEnabled(.edit))
        await window.startEdit()
        #expect(window.edit == nil)
        #expect(window.detail == nil)
        #expect(window.notice == "prod-us-east is read-only.")

        settings.setReadOnly(false, context: "prod-us-east")
        let metrics = try #require(window.types.first { $0.kind == "PodMetrics" })
        #expect(window.editRefusal(for: ObjectRef(type: metrics, namespace: "payments", name: "a"))?.hasSuffix("can't be edited.") == true)
    }

    @Test func applyingSavesTheDraftAndReturnsToTheYAML() async throws {
        let edit = try await editWithChanges()
        await edit.check()
        await window.applyEdit()
        #expect(window.edit == nil)
        #expect(window.detail == .yaml)
        #expect(window.notice == "Applied changes to deployment/checkout-api.")
        await window.refreshDetail()
        #expect(window.yaml?.contains("cpu: 500m") == true)
    }

    @Test func switchingTabsAndReloadingKeepTheDraft() async throws {
        let edit = try await editWithChanges()
        window.perform(.events)
        await window.refreshDetail()
        await window.reload()
        await window.startEdit()
        #expect(window.detail == .yaml)
        #expect(window.edit === edit)
    }

    @Test func anUnchangedDraftClosesWithoutAsking() async throws {
        await window.startEdit()
        window.perform(.back)
        try await until { window.detail == nil }
        #expect(window.edit == nil)
    }

    /// The actions that leave an object while its detail page is open.
    enum Exit: CaseIterable {
        case back, nextRow, previousRow, card, type, forwards, namespace, context, children, command, namespaceCommand

        @MainActor func take(_ window: WindowModel) async {
            switch self {
            case .back: window.perform(.back)
            case .nextRow: window.perform(.moveDown)
            case .previousRow: window.perform(.moveUp)
            case .card: window.select(window.rows[0].id) {}
            case .type: await window.show(.resource(DemoCluster.types[0]))
            case .forwards: await window.show(.forwards)
            case .namespace: await window.setNamespace(.all)
            case .context: await window.connect(to: DemoCluster.contexts[1])
            case .children: await window.openChildren()
            case .command: await window.run(command: "pods kube-system")
            case .namespaceCommand: await window.run(command: "ns default")
            }
        }
    }

    @Test(arguments: Exit.allCases)
    func leavingAChangedDraftAsksFirst(exit: Exit) async throws {
        // The middle row has a neighbor on both sides.
        window.selection = window.rows[1].id
        let edit = try await editWithChanges()
        let selection = window.selection, destination = window.destination, context = window.context, namespace = window.namespace

        var leaving = Task { await exit.take(window) }
        try await until { window.isAskingToDiscard }
        window.answerDiscard(false)
        await leaving.value
        #expect(window.edit === edit)
        #expect(window.selection == selection)
        #expect(window.destination == destination)
        #expect(window.context == context)
        #expect(window.namespace == namespace)
        #expect(!window.isAskingToDiscard)

        leaving = Task { await exit.take(window) }
        try await until { window.isAskingToDiscard }
        window.answerDiscard(true)
        await leaving.value
        try await until { window.edit == nil }
        #expect(!window.isAskingToDiscard)
        try await until { window.detail == nil || window.selection != selection }
    }

    @Test func aSecondActionReplacesTheOneWaitingForAnAnswer() async throws {
        _ = try await editWithChanges()
        let first = Task { await window.show(.forwards) }
        try await until { window.isAskingToDiscard }
        let second = Task { await window.show(.resource(DemoCluster.types[0])) }
        await first.value
        window.answerDiscard(true)
        await second.value
        #expect(window.currentType?.id == "pods")
    }

    @Test(arguments: ["ctx prdo", "ns nowhere", "deploy", "owner Nobody/none", "owner", "not a type"])
    func commandsThatStayOnTheObjectKeepTheDraft(command: String) async throws {
        let edit = try await editWithChanges()
        await window.run(command: command)
        #expect(!window.isAskingToDiscard)
        #expect(window.edit === edit)
    }

    @Test func openingTheEditedCardAgainKeepsTheDraft() async throws {
        let edit = try await editWithChanges()
        var opened = false
        window.select(try #require(window.selection)) { opened = true }
        #expect(opened)
        #expect(window.edit === edit)
    }

    @Test func movingPastTheLastRowKeepsTheDraft() async throws {
        window.selection = window.rows.last?.id
        let edit = try await editWithChanges()
        window.perform(.moveDown)
        #expect(!window.isAskingToDiscard)
        #expect(window.edit === edit)
    }

    @Test func tabsWorkWhileTheFilterHidesTheEditedRow() async throws {
        let edit = try await editWithChanges()
        window.perform(.events)
        window.filterText = "no row has this name"
        #expect(window.selectedRef == nil)
        #expect(window.isEnabled(.yaml))
        window.perform(.edit)
        try await until { window.detail == .yaml }
        window.perform(.describe)
        #expect(window.detail == .describe)
        #expect(window.edit === edit)
    }

    @Test func keepingTheDraftKeepsTheFocus() async throws {
        await window.openChildren()
        let edit = try await editWithChanges()
        window.focusRequest = nil
        window.perform(.up)
        try await until { window.isAskingToDiscard }
        window.answerDiscard(false)
        try await until { !window.isAskingToDiscard }
        await Task.yield()
        #expect(window.focusRequest == nil)
        #expect(window.edit === edit)
        #expect(!window.scopes.isEmpty)
    }

    @Test func actionsThatLeaveTheObjectDoNothingWhileTheDiffIsOpen() async throws {
        let edit = try await editWithChanges()
        await edit.check()
        await window.show(.forwards)
        #expect(!window.isAskingToDiscard)
        #expect(window.edit === edit)
    }

    @Test func cancellingTheEditStaysOnTheYAMLTab() async throws {
        _ = try await editWithChanges()
        window.cancelEdit()
        try await until { window.isAskingToDiscard }
        window.answerDiscard(true)
        try await until { window.edit == nil }
        #expect(window.detail == .yaml)
    }

    @Test func cancellingShowsTheObjectAsItIsNow() async throws {
        let edit = try await editWithChanges()
        await window.refreshDetail()
        let cluster = try #require(window.activeCluster)
        let current = try await cluster.yaml(edit.target)
        _ = try await cluster.update(edit.target, yaml: current.replacing("memory: 512Mi", with: "memory: 1Gi"), dryRun: false)
        window.cancelEdit()
        try await until { window.isAskingToDiscard }
        window.answerDiscard(true)
        try await until { window.yaml?.contains("memory: 1Gi") == true }
    }

    @Test func aChangedDraftStaysOpenAfterItsRowIsGone() async throws {
        let edit = try await editWithChanges()
        try await #require(window.activeCluster).delete(edit.target)
        await window.reload()
        #expect(window.edit === edit)
        #expect(window.editedRowIsMissing)
        #expect(window.detail == .yaml)

        await edit.check()
        #expect(edit.problem?.contains("not found") == true)

        // The object is gone, so ending the edit closes the page.
        window.cancelEdit()
        try await until { window.isAskingToDiscard }
        window.answerDiscard(true)
        try await until { window.detail == nil }
        #expect(window.selection == window.rows.first?.id)
    }

    @Test func anUnchangedDraftClosesWithItsRow() async throws {
        await window.startEdit()
        let ref = try #require(window.edit?.target)
        try await #require(window.activeCluster).delete(ref)
        await window.reload()
        #expect(window.edit == nil)
        #expect(window.detail == nil)
    }
}
