import Foundation
import KubeKit
import Testing
@testable import StateKit

@MainActor
@Suite struct WindowModelTests {
    let settings: Settings
    let app: AppModel
    let window: WindowModel

    init() async throws {
        let suite = "binnacle-tests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        settings = Settings(defaults: defaults)
        app = AppModel(settings: settings, source: .demo)
        window = WindowModel(app: app)
        await window.connect(to: try #require(app.initialContext))
    }

    @Test func connectingShowsTheFirstPinnedTypeInTheContextNamespace() {
        #expect(window.connection == .connected(version: "v1.33.2"))
        #expect(window.currentType?.id == "pods")
        #expect(window.namespace == .named("payments"))
        #expect(window.rows.count == 14)
        #expect(window.selection == window.rows.first?.id)
        #expect(settings.lastContext == "prod-us-east")
    }

    @Test func resumingReloadsTheTableAndReadsFollowedLogsAgain() async throws {
        window.detail = .logs
        await window.refreshDetail()
        try await until { !window.logs.isStreaming && !window.logs.lines.isEmpty }
        let lines = window.logs.lines.count
        let other = try #require(window.rows.last)
        let type = try #require(window.currentType)
        try await #require(window.activeCluster).delete(ObjectRef(type: type, namespace: other.namespace, name: other.name))

        await window.resume()
        #expect(window.rows.count == 13)
        #expect(window.logs.isStreaming)
        try await until { !window.logs.isStreaming }
        #expect(window.logs.lines.count == lines)
    }

    @Test func resumingRestartsOnlyFollowedLogs() async throws {
        window.detail = .logs
        await window.refreshDetail()
        window.logs.follow = false
        try await until { !window.logs.isStreaming }
        await window.resume()
        #expect(!window.logs.isStreaming)
    }

    @Test func replacingTheConnectedContextConnectsAgain() async throws {
        let type = try #require(window.types.first { $0.id == "services" })
        await window.show(.resource(type))
        await window.contextsChanged(["staging"])
        #expect(window.currentType?.id == "services")
        await window.contextsChanged(["prod-us-east"])
        #expect(window.connection == .connected(version: "v1.33.2"))
        #expect(window.currentType?.id == "pods")
    }

    @Test func pinnedTypesFollowSettingsAndSkipTypesTheClusterLacks() {
        settings.pinnedTypes = ["nodes", "widgets.example.dev", "pods"]
        #expect(window.pinnedTypes.map(\.id) == ["nodes", "pods"])
    }

    @Test func pinnedTypesLeaveTheirGroup() {
        settings.pinnedTypes = ["pods", "statefulsets.apps", "daemonsets.apps", "deployments.apps", "replicasets.apps"]
        let core = window.groups.first { $0.name == "core" }
        #expect(core?.types.contains { $0.id == "pods" } == false)
        #expect(core?.types.contains { $0.id == "services" } == true)
        // The test pins every apps type that the demo cluster serves, so the apps group disappears.
        #expect(!window.groups.contains { $0.name == "apps" })
    }

    @Test func pinnedTypesAreCountedInTheNamespace() async {
        await window.refreshCounts()
        #expect(window.counts["pods"] == TypeCount(rows: 14, needsAttention: true))
        #expect(window.counts["deployments.apps"]?.rows == 3)
        #expect(window.counts["events"]?.needsAttention == true)
        #expect(window.counts["nodes"] == nil)
    }

    @Test func aReloadRecountsTheShownType() async throws {
        let ref = try #require(window.selectedRef)
        try await #require(window.activeCluster).delete(ref)
        await window.reload()
        #expect(window.counts["pods"]?.rows == 13)
    }

    @Test func aLabelSelectorDoesNotChangeTheCount() async {
        await window.setLabelChips([LabelChip("app=webhook-relay")])
        #expect(window.rows.count == 4)
        #expect(window.counts["pods"]?.rows == 14)
    }

    @Test func countsDropAnUnpinnedTypeOnceAnotherTypeIsShown() async throws {
        await window.refreshCounts()
        await window.togglePin(try #require(ResourceType.named("deploy", in: window.types)))
        #expect(window.counts["deployments.apps"] == nil)

        await window.run(command: "cm")
        #expect(window.counts["configmaps"] != nil)
        await window.run(command: "pods")
        #expect(window.counts["configmaps"] == nil)
    }

    @Test func pinningATypeCountsItAtOnce() async throws {
        await window.togglePin(try #require(ResourceType.named("cm", in: window.types)))
        #expect(window.counts["configmaps"] != nil)
    }

    @Test func changingTheNamespaceDropsTheOldCounts() async {
        await window.refreshCounts()
        await window.setNamespace(.named("kube-system"))
        // Only the type on screen has been listed in the new namespace so far.
        #expect(window.counts["deployments.apps"] == nil)
        #expect(window.counts["pods"] != nil)
    }

    @Test func filterAndSortShapeTheVisibleRows() {
        window.filterText = "relay"
        #expect(window.rows.count == 4)
        window.sort = TableSort(column: "Age")
        #expect(window.rows.map(\.name) == ["webhook-relay-3", "webhook-relay-2", "webhook-relay-0", "webhook-relay-1"])
        window.filterText = "!Running"
        #expect(window.rows.count == 4)
    }

    @Test func selectionMovesAndStopsAtTheEnds() {
        window.moveSelection(by: 1)
        #expect(window.selectedRow?.name == "checkout-api-7d9f8b6c4-q4tjr")
        window.moveSelection(by: -5)
        #expect(window.selectedRow?.name == "checkout-api-7d9f8b6c4-m8wzn")
        window.moveSelection(by: 100)
        #expect(window.selectedRow?.name == "webhook-relay-3")
    }

    @Test func commandsNavigate() async {
        await window.run(command: "deploy")
        #expect(window.currentType?.id == "deployments.apps")
        #expect(window.rows.map(\.name) == ["checkout-api", "checkout-worker", "pgbouncer"])

        await window.run(command: "ns all")
        #expect(window.namespace == .all)
        #expect(window.showsNamespaceColumn)

        await window.run(command: "pf")
        #expect(window.destination == .forwards)

        await window.run(command: "ctx staging")
        #expect(window.context?.name == "staging")
    }

    @Test func badCommandsLeaveANoticeAndChangeNothing() async {
        await window.run(command: "frobnicate")
        #expect(window.notice == "No resource type is called frobnicate.")
        await window.run(command: "ns nowhere")
        #expect(window.notice == "No namespace is called nowhere.")
        await window.run(command: "ctx nowhere")
        #expect(window.notice == "No context is called nowhere.")
        #expect(window.currentType?.id == "pods")
        #expect(window.namespace == .named("payments"))
    }

    @Test func changesWaitForConfirmation() async throws {
        let ref = try #require(window.selectedRef)
        window.request(.delete(ref))
        #expect(window.pendingAction == .delete(ref))
        await window.confirm(try #require(window.pendingAction))
        #expect(window.pendingAction == nil)
        #expect(window.notice == "Deleted pod/checkout-api-7d9f8b6c4-m8wzn.")
    }

    @Test func confirmingWorksAfterTheAlertHasClearedThePendingAction() async throws {
        let ref = try #require(window.selectedRef)
        window.request(.delete(ref))
        let shown = try #require(window.pendingAction)
        window.pendingAction = nil
        await window.confirm(shown)
        #expect(window.notice?.hasPrefix("Deleted") == true)
    }

    @Test func aRowTheFilterHidesIsNotSelected() async throws {
        #expect(window.selectedRef != nil)
        window.filterText = "ledger"
        #expect(window.selectedRef == nil)
    }

    @Test func requestingAChangeToAnotherRowLeavesTheDetailPageOpen() async throws {
        let open = window.selection
        window.detail = .shell
        await window.refreshDetail()
        window.requestChange(.delete, to: try #require(window.rows.last))
        #expect(window.pendingAction?.ref.name == window.rows.last?.name)
        #expect(window.selection == open)
        #expect(window.shell.connection != nil)
    }

    @Test func readOnlyContextsRefuseChanges() async throws {
        let ref = try #require(window.selectedRef)
        settings.setReadOnly(true, context: "prod-us-east")
        window.request(.delete(ref))
        #expect(window.pendingAction == nil)
        #expect(window.notice == "prod-us-east is read-only.")
    }

    @Test func markingAContextReadOnlyWhileTheDialogIsOpenStopsTheChange() async throws {
        let ref = try #require(window.selectedRef)
        window.request(.delete(ref))
        settings.setReadOnly(true, context: "prod-us-east")
        await window.confirm(try #require(window.pendingAction))
        #expect(window.notice == "prod-us-east is read-only.")
    }

    @Test func changesATypeDoesNotSupportAreRefused() async throws {
        let ref = try #require(window.selectedRef)
        #expect(window.refusal(for: .restart(ref)) == "Pods can't be restarted.")
        #expect(window.refusal(for: .scale(ref, replicas: 2)) == "Pods can't be scaled.")
        await window.run(command: "deploy")
        let deployment = try #require(window.selectedRef)
        #expect(window.refusal(for: .scale(deployment, replicas: 2)) == nil)
        #expect(window.replicas(of: try #require(window.selectedRow)) == 3)
    }

    @Test func theSearchFieldAcceptsFiltersAndCommands() async throws {
        window.searchText = "ledger"
        #expect(window.filterText == "ledger")
        #expect(window.commandText == nil)

        window.searchText = ":depl"
        #expect(window.filterText.isEmpty)
        #expect(window.searchText == ":depl")
        await window.submitSearch()
        #expect(window.currentType?.id == "deployments.apps")
        #expect(window.searchText.isEmpty)
    }

    @Test func returnRunsTheCompletionTheUserMovedTo() {
        let names = window.completions(for: "ns ")
        #expect(window.commandLine(for: "ns ", highlighted: 1) == names[1].line(replacing: "ns "))
    }

    @Test func returnCompletesOnlyAPartlyTypedName() {
        #expect(window.commandLine(for: "ns pay") == "ns payments")
        #expect(window.commandLine(for: "ns ") == "ns ")
        #expect(window.commandLine(for: "ctx") == "ctx")
        #expect(window.commandLine(for: "po payments") == "po payments")
        #expect(window.commandLine(for: "ns nowhere") == "ns nowhere")
    }

    @Test func theDetailPageLoadsItsTab() async throws {
        window.detail = .describe
        await window.refreshDetail()
        #expect(window.description?.sections.first?.title == "Overview")
        window.detail = .yaml
        await window.refreshDetail()
        #expect(window.yaml?.contains("name: checkout-api-7d9f8b6c4-m8wzn") == true)
        window.detail = .events
        await window.refreshDetail()
        #expect(window.events?.rows.count == 3)
    }

    @Test func theSelectionLoadsOnlyWhileADetailPageIsOpen() async {
        await window.refreshDetail()
        #expect(window.description == nil)
        #expect(window.logs.target == nil)
    }

    @Test func logsReadTheSelectedPod() async throws {
        window.detail = .logs
        await window.refreshDetail()
        try await Task.sleep(for: .milliseconds(100))
        #expect(window.logs.target == window.selectedRef)
        #expect(window.logs.lines.count == 9)
        #expect(window.logs.lines.last?.level == .error)
        #expect(window.logs.containers == ["api", "envoy"])
        window.logs.filter = "retry"
        #expect(window.logs.lines.count == 3)
        #expect(window.logs.text().split(separator: "\n").count == 3)
    }

    @Test func aShellOpensInTheSelectedPodsFirstContainer() async throws {
        window.detail = .shell
        await window.refreshDetail()
        let ref = try #require(window.selectedRef)
        #expect(window.shell.target == ref)
        #expect(window.shell.pod == window.shell.pods.first { $0.name == ref.name }?.id)
        #expect(window.shell.activeContainer == "api")
        #expect(window.shell.connection != nil)
    }

    @Test func aShellKeepsRunningOnOtherTabsAndEndsWithThePage() async {
        window.detail = .shell
        await window.refreshDetail()
        let connected = window.shell.connectionID
        window.detail = .logs
        await window.refreshDetail()
        #expect(window.shell.connectionID == connected)
        #expect(window.shell.connection != nil)
        window.detail = nil
        await window.refreshDetail()
        #expect(window.shell.connection == nil)
        #expect(window.shell.target == nil)
    }

    @Test func aReadOnlyContextRefusesAShell() async throws {
        settings.setReadOnly(true, context: try #require(window.context).name)
        window.perform(.shell)
        #expect(window.notice == "prod-us-east is read-only.")
        window.detail = .shell
        await window.refreshDetail()
        #expect(window.detailProblem == "prod-us-east is read-only.")
        #expect(window.shell.connection == nil)
    }

    @Test func sOpensAShellOnPodsAndScalesOtherTypes() throws {
        let pods = try #require(window.types.first { $0.isPod })
        let deployments = try #require(window.types.first { $0.id == "deployments.apps" })
        #expect(WindowAction.forKey("s", type: pods) == .shell)
        #expect(WindowAction.forKey("s", type: deployments) == .scale)
    }

    @Test(arguments: [
        (ExecStatus?.some(.exited(code: 3)), "The shell exited with code 3."),
        (.failed("container sidecar is not valid"), "container sidecar is not valid"),
        (nil, "The connection closed."),
    ])
    func anEndedShellSaysWhyAndOffersReconnect(status: ExecStatus?, note: String) async {
        window.detail = .shell
        await window.refreshDetail()
        window.shell.end(status, connection: window.shell.connectionID)
        #expect(window.shell.connection == nil)
        #expect(window.shell.note == note)
        #expect(window.shell.canReconnect)
    }

    @Test func theEndOfAReplacedConnectionIsIgnored() async {
        window.detail = .shell
        await window.refreshDetail()
        let old = window.shell.connectionID
        await window.shell.reconnect()
        window.shell.end(nil, connection: old)
        #expect(window.shell.connection != nil)
        #expect(window.shell.note == nil)
    }

    @Test func turningOnReadOnlyClosesAnIdleShell() async throws {
        window.detail = .shell
        await window.refreshDetail()
        let context = try #require(window.context).name
        settings.setReadOnly(true, context: context)
        try await until { window.shell.connection == nil }
        #expect(window.shell.note == "Binnacle closed the shell because prod-us-east is read-only.")
        #expect(!window.shell.canReconnect)
        await window.shell.reconnect()
        #expect(window.shell.connection == nil)
        settings.setReadOnly(false, context: context)
        try await until { window.shell.canReconnect }
    }

    @Test(arguments: [
        (ShellActivity.busy, "prod-us-east is read-only. The shell stays open because a command is running."),
        (.unknown, "prod-us-east is read-only. The shell stays open because Binnacle can't tell whether a command is running."),
    ])
    func aShellThatMayBeRunningACommandStaysOpen(activity: ShellActivity, note: String) async {
        window.detail = .shell
        await window.refreshDetail()
        window.shell.apply(activity, refusal: "prod-us-east is read-only.")
        #expect(window.shell.connection != nil)
        #expect(window.shell.note == note)
        window.shell.end(.exited(code: 0), connection: window.shell.connectionID)
        #expect(window.shell.note == "The shell exited with code 0.")
    }

    @Test func steppingThroughRowsKeepsTheTabAndFollowsTheSelection() async throws {
        window.detail = .logs
        await window.refreshDetail()
        window.perform(.moveDown)
        window.perform(.moveDown)
        window.perform(.moveDown)
        await window.refreshDetail()
        try await Task.sleep(for: .milliseconds(100))
        let ref = try #require(window.selectedRef)
        #expect(window.detail == .logs)
        #expect(window.logs.target == ref)
        #expect(Set(window.logs.buffer.lines.map(\.pod)) == [ref.name])
    }

    @Test func logsStreamOnlyOnTheLogsTab() async throws {
        window.detail = .logs
        await window.refreshDetail()
        #expect(window.logs.target != nil)
        window.detail = .describe
        await window.refreshDetail()
        #expect(window.logs.target == nil)
        #expect(!window.logs.isStreaming)
    }

    @Test func goingBackClosesThePageAndTheStream() async throws {
        window.detail = .logs
        await window.refreshDetail()
        window.perform(.back)
        await window.refreshDetail()
        #expect(window.detail == nil)
        #expect(window.logs.target == nil)
    }

    @Test func showingAnotherTypeClosesThePage() async {
        window.detail = .describe
        await window.run(command: "deploy")
        #expect(window.detail == nil)
    }

    @Test func aDetailPageWhoseObjectDisappearsCloses() async throws {
        let ref = try #require(window.selectedRef)
        window.detail = .describe
        // Someone else deletes the pod, and the watch reloads the table.
        try await #require(window.activeCluster).delete(ref)
        await window.reload()
        #expect(window.detail == nil)
        #expect(window.notice == "\(ref.title) is no longer in the table.")
    }

    @Test func aDetailPageClosesWhenItsObjectDisappearsBehindTheFilter() async throws {
        let ref = try #require(window.selectedRef)
        window.detail = .describe
        window.filterText = "no-pod-matches-this"
        try await #require(window.activeCluster).delete(ref)
        await window.reload()
        #expect(window.detail == nil)
        #expect(window.notice == "\(ref.title) is no longer in the table.")
    }
    @Test func deletingTheShownObjectReturnsToTheTable() async throws {
        let ref = try #require(window.selectedRef)
        window.detail = .yaml
        window.request(.delete(ref))
        await window.confirm(try #require(window.pendingAction))
        #expect(window.detail == nil)
        #expect(window.notice == "Deleted \(ref.title).")
    }

    @Test func podsShowUsageFromTheMetricsAPI() throws {
        #expect(window.table.columns.map(\.name) == ["Name", "Ready", "Status", "Restarts", "IP", "Node", "CPU", "MEM", "%CPU/R", "%CPU/L", "%MEM/R", "%MEM/L", "Age"])
        let ledger = try #require(window.rows.first { $0.name == "ledger-0" })
        #expect(ledger.cells[6...11].map(\.text) == ["1210m", "2048Mi", "121%", "", "100%", ""])
    }

    @Test func usageSurvivesATableReload() async {
        await window.reload()
        #expect(window.table.columns.contains { $0.name == "CPU" })
    }

    @Test func onlyPodsAndNodesShowUsage() async {
        await window.run(command: "nodes")
        #expect(window.table.columns.map(\.name).contains("%CPU"))
        await window.run(command: "deploy")
        #expect(!window.table.columns.contains { $0.name == "CPU" })
    }

    @Test func wideModeAppliesToOneTypeAndItsScopedTables() async {
        window.perform(.toggleWide)
        #expect(window.isWide)
        await window.run(command: "services")
        #expect(!window.isWide)
        await window.run(command: "deploy")
        await window.openChildren()
        #expect(window.currentType?.isPod == true)
        #expect(window.isWide)
        window.perform(.toggleWide)
        #expect(settings.wideTypes.isEmpty)
    }

    @Test func wideModeNeedsAWideColumn() async {
        await window.run(command: "configmaps")
        #expect(!window.isEnabled(.toggleWide))
        window.perform(.toggleWide)
        #expect(settings.wideTypes.isEmpty)
        #expect(window.notice == "The Config Maps table has no wide columns.")
    }

    @Test func wideModeChangesOnlyFromTheTable() {
        window.detail = .describe
        #expect(!window.isEnabled(.toggleWide))
        window.perform(.toggleWide)
        #expect(settings.wideTypes.isEmpty)
        #expect(window.notice == nil)
    }

    @Test func settingsPersist() throws {
        let suite = "binnacle-tests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        let first = Settings(defaults: defaults)
        first.setReadOnly(true, context: "prod")
        first.togglePin("nodes")
        first.togglePin("pods")
        first.wideTypes = ["pods"]
        let second = Settings(defaults: defaults)
        #expect(second.isReadOnly("prod"))
        #expect(second.pinnedTypes == ["deployments.apps", "services", "events", "nodes"])
        #expect(second.wideTypes == ["pods"])
        defaults.removePersistentDomain(forName: suite)
    }

    @Test func reloadsColumnLayoutForEachType() throws {
        let suite = "binnacle-tests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        let first = Settings(defaults: defaults)
        first.columnLayouts["pods"] = Data("pods".utf8)
        first.columnLayouts["nodes"] = Data("nodes".utf8)
        let second = Settings(defaults: defaults)
        #expect(second.columnLayouts["pods"] == Data("pods".utf8))
        #expect(second.columnLayouts["nodes"] == Data("nodes".utf8))
        #expect(second.columnLayouts["services"] == nil)
        defaults.removePersistentDomain(forName: suite)
    }
}

@MainActor
@Suite struct WindowActionTests {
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
    }

    @Test func keysFollowK9s() {
        #expect(WindowAction.forKey("l") == .logs)
        #expect(WindowAction.forKey("d") == .describe)
        #expect(WindowAction.forKey("e") == .edit)
        #expect(WindowAction.forKey("v") == .events)
        #expect(WindowAction.forKey("d", control: true) == .delete)
        #expect(WindowAction.forKey("F") == .portForward)
        #expect(WindowAction.forKey("t") == .transfer)
        #expect(WindowAction.forKey("J") == .jumpToOwner)
        #expect(WindowAction.forKey("f") == nil)
        #expect(WindowAction.forKey("w", control: true) == .toggleWide)
        #expect(WindowAction.forKey("w") == nil)
        #expect(WindowAction.forKey("x", control: true) == nil)
    }

    @Test func everyKeyHintMapsBackToItsAction() {
        // `s` opens a shell only on pods.
        let pods = ResourceType(group: "", version: "v1", resource: "pods", kind: "Pod", namespaced: true, shortNames: ["po"])
        // Return reaches the table as its primary action, not as a key press.
        for action in WindowAction.allCases where action != .open {
            guard let hint = action.keyHint, hint.count == 1, let character = hint.first else { continue }
            #expect(WindowAction.forKey(character, type: action == .shell ? pods : nil) == action)
        }
    }

    @Test func tabActionsOpenTheDetailPageAndSwitchTabs() {
        #expect(!window.isEnabled(.back))
        window.perform(.events)
        #expect(window.detail == .events)
        window.perform(.logs)
        #expect(window.detail == .logs)
        #expect(window.isEnabled(.back))
    }

    @Test func tabActionsNeedASelection() {
        window.filterText = "nothing-matches-this"
        window.perform(.describe)
        #expect(window.detail == nil)
    }

    @Test func scaleOnAPodExplainsInsteadOfOpeningASheet() async {
        window.perform(.scale)
        #expect(window.sheet == nil)
        #expect(window.notice == "Pods can't be scaled.")
        await window.run(command: "deploy")
        window.perform(.scale)
        #expect(window.sheet == .scale(window.selectedRef!, current: 3))
        // The sheet must not carry over to the next context.
        await window.disconnect()
        #expect(window.sheet == nil)
    }

    @Test func enabledActionsFollowTheSelectionAndReadOnly() async {
        #expect(window.isEnabled(.delete) && window.isEnabled(.logs) && window.isEnabled(.portForward))
        #expect(!window.isEnabled(.restart) && !window.isEnabled(.clearFilter))
        settings.setReadOnly(true, context: "prod-us-east")
        #expect(!window.isEnabled(.delete))
        await window.run(command: "nodes")
        #expect(!window.isEnabled(.logs) && !window.isEnabled(.portForward))
    }

    @Test func forwardPortsComeFromThePodOrTheService() async throws {
        let pod = try #require(window.selectedRef)
        #expect(try await window.forwardPorts(for: pod).map(\.title) == ["8080 (http)", "9901 (admin)"])
        await window.run(command: "svc")
        let service = try #require(window.selectedRef)
        #expect(try await window.forwardPorts(for: service).map(\.number) == [80, 9901])
    }

    @Test func goToResourceOpensThePaletteAndKeepsTypedText() {
        window.perform(.focusCommand)
        #expect(window.commandText == "")
        window.commandText = "dep"
        window.perform(.focusCommand)
        #expect(window.commandText == "dep")
    }

    @Test func closingThePaletteFocusesTheTable() {
        window.perform(.focusCommand)
        window.closeCommandPalette()
        #expect(window.commandText == nil)
        #expect(window.focusRequest == .table)
    }

    @Test func closingThePaletteOverAPageFocusesThePage() async {
        await window.run(command: "pods")
        window.selection = window.rows.first?.id
        window.perform(.describe)
        window.perform(.focusCommand)
        window.closeCommandPalette()
        #expect(window.focusRequest == .detail)
    }

    @Test func aCommandThatClosesThePageFocusesTheTable() async {
        await window.run(command: "pods")
        window.selection = window.rows.first?.id
        window.perform(.describe)
        window.perform(.focusCommand)
        await window.submitCommand("deploy")
        #expect(window.commandText == nil)
        #expect(window.detail == nil)
        #expect(window.focusRequest == .table)
    }

    @Test func clearFilterReturnsFocusToTheTable() {
        window.filterText = "relay"
        window.perform(.clearFilter)
        #expect(window.filterText.isEmpty)
        #expect(window.focusRequest == .table)
    }

    @Test func clearFilterRemovesTheChipsToo() async {
        await window.setLabelChips([LabelChip("app=ledger")])
        #expect(window.isEnabled(.clearFilter))
        window.perform(.clearFilter)
        #expect(window.labelChips.isEmpty)
    }

    @Test func returnTurnsLabelTextIntoAChip() async {
        window.filterText = " -l app=webhook-relay"
        await window.commitFilter()
        #expect(window.labelChips == [LabelChip("app=webhook-relay")])
        #expect(window.filterText.isEmpty)
        #expect(window.rows.count == 4)
    }

    @Test func returnOnAPatternKeepsTheText() async {
        window.filterText = "relay"
        await window.commitFilter()
        #expect(window.labelChips.isEmpty)
        #expect(window.filterText == "relay")
    }

    @Test func aRepeatedSelectorMakesOneChip() async {
        await window.setLabelChips([LabelChip("app=ledger")])
        window.filterText = "-l app=ledger"
        await window.commitFilter()
        #expect(window.labelChips.count == 1)
    }

    /// `-[01]$` alone also matches the ledger and cache pods. The chip leaves only the relays.
    @Test func aChipCombinesWithTypedText() async {
        await window.setLabelChips([LabelChip("app=webhook-relay")])
        window.filterText = "-[01]$"
        #expect(window.rows.map(\.name).sorted() == ["webhook-relay-0", "webhook-relay-1"])
    }
}
