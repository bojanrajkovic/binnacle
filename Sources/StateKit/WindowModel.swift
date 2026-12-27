import Foundation
import KubeKit
import Observation
import OSLog

/// What a window's main pane shows.
public enum Destination: Hashable, Sendable {
    case resource(ResourceType)
    case forwards
}

/// A change to a cluster that waits for the user to confirm it.
public enum PendingAction: Identifiable, Equatable, Sendable {
    case delete(ObjectRef)
    case restart(ObjectRef)
    case scale(ObjectRef, replicas: Int)

    public var id: String { "\(verb) \(ref.path)" }

    public var ref: ObjectRef {
        switch self {
        case .delete(let ref), .restart(let ref), .scale(let ref, _): ref
        }
    }

    public var verb: String {
        switch self {
        case .delete: "Delete"
        case .restart: "Restart"
        case .scale: "Scale"
        }
    }
}

/// A tab of the detail page that slides in over the table.
public enum DetailTab: String, Sendable, Identifiable {
    case describe = "Describe"
    case yaml = "YAML"
    case events = "Events"
    case logs = "Logs"
    case shell = "Shell"

    case history = "History"
    case values = "Values"
    case manifest = "Manifest"
    case notes = "Notes"

    public var id: String { rawValue }

    /// The tabs on an object's page.
    public static let object: [DetailTab] = [.describe, .yaml, .events, .logs, .shell]
    /// The tabs on a managed release's page.
    public static let release: [DetailTab] = [.history, .values, .manifest, .notes]
}

/// One label selector in the filter field, such as `app=checkout`, drawn as a chip.
public struct LabelChip: Identifiable, Hashable, Sendable {
    public let selector: String
    public var id: String { selector }

    public init(_ selector: String) {
        self.selector = selector
    }
}

/// The number of rows a type has in the window's namespace, and whether any of them needs
/// attention. The sidebar shows both.
public struct TypeCount: Equatable, Sendable {
    public let rows: Int
    /// Whether any row is failing or is a Warning event.
    public let needsAttention: Bool
}

extension TypeCount {
    init(_ table: ResourceTable) {
        self.init(rows: table.rows.count, needsAttention: table.needsAttention)
    }
}

/// One window's state: its context, the table it shows, and the selected object.
///
/// Each window owns a connection, so two windows can show two clusters side by side.
@Observable @MainActor
public final class WindowModel {
    public enum Connection: Equatable, Sendable {
        case idle
        case connecting
        case connected(version: String)
        case failed(String)
        /// The user has to sign in on the OIDC provider's page. The text is the reason for signing in,
        /// or the error from the last try. Only the iPhone and iPad app uses this case, because on a
        /// Mac the credential plugin signs in.
        case needsSignIn(String)
    }

    public let app: AppModel
    public let logs = LogsModel()
    public let shell = ShellModel()

    public private(set) var context: ContextInfo?
    public private(set) var connection: Connection = .idle
    /// The version of the cluster that the window last connected to.
    private var clusterVersion = ""
    public private(set) var types: [ResourceType] = []
    public private(set) var namespaces: [String] = []
    public private(set) var namespace: NamespaceChoice = .all

    public private(set) var destination: Destination?
    /// One scope for each Return or ⇧J that narrowed the table, outermost first. Empty when the
    /// table shows every object of its type.
    public private(set) var scopes: [Scope] = []
    /// The table on screen: the server's table, plus usage columns for Pods and Nodes when the
    /// cluster serves metrics.
    public private(set) var table: ResourceTable = .empty
    /// The table as the server sent it. It's stored apart from the usage, so a watch reload and a
    /// metrics poll each replace only their own part.
    private var listed: ResourceTable = .empty { didSet { mergeUsage() } }
    /// The latest metrics, or nil when the type isn't measured or the metrics API failed.
    private var usage: [String: ComputeAmounts]? { didSet { mergeUsage() } }
    /// Every count taken in the current namespace, including counts for types that are no longer
    /// pinned or on screen.
    private var counted: [String: TypeCount] = [:]
    /// The releases behind the Managed Releases table.
    private var releases: ReleaseList = .empty
    /// The charts that `showReleases` read from Helm records, for releases whose labels don't name
    /// their chart.
    private var recordCharts: [ReleaseRevision: String] = [:]
    /// The revisions whose records were requested since the table opened. `showReleases` skips
    /// these, so a reload doesn't repeat a failed request.
    private var requestedRecords: Set<ReleaseRevision> = []
    /// The contents of the release whose objects the table lists. Nil for every other table.
    private var releaseContents: ReleaseContents?
    public private(set) var isLoading = false
    public private(set) var tableProblem: String?
    public private(set) var lastUpdated: Date?

    public var filterText = ""
    /// The label selectors typed after `-l`, one per chip in the filter field.
    public internal(set) var labelChips: [LabelChip] = []
    public var sort: TableSort?
    public var selection: ResourceTable.Row.ID? {
        didSet {
            guard selection != oldValue else { return }
            edit = nil
            startDetailLoad()
            startLogsLoad(waiting: .milliseconds(150))
        }
    }
    /// The open tab of the selection's detail page, or nil while the table shows. The selection's
    /// description, YAML, events, and logs load only while a tab is open.
    public var detail: DetailTab? {
        didSet {
            guard detail != oldValue else { return }
            if detail == nil { edit = nil }
            startDetailLoad()
            startLogsLoad(waiting: .zero)
        }
    }

    public private(set) var description: ObjectDescription?
    public private(set) var yaml: String?
    public private(set) var events: ResourceTable?
    public private(set) var detailProblem: String?
    /// The open page of a managed release. Nil on an object's page and on the table.
    public private(set) var releasePage: ReleaseModel?
    /// The edit in progress on the YAML tab. It stays open when the user switches to another tab.
    public private(set) var edit: EditModel?
    /// Resumes the action that waits for the user to discard or keep a draft.
    private var discardAnswer: CheckedContinuation<Bool, Never>?

    /// A change waiting for confirmation. Setting it shows the dialog.
    public var pendingAction: PendingAction?
    /// The result of the last command or change, shown until the next one.
    public var notice: String?
    public var sheet: WindowSheet?
    /// Set to move keyboard focus. The view clears it once it has moved.
    public var focusRequest: FocusRequest?
    /// The text in the command palette, or nil while the palette is closed.
    public var commandText: String?

    private var cluster: (any ClusterClient)?
    private var watch: Task<Void, Never>?
    private var scheduledReload: Task<Void, Never>?
    /// Each counts the starts of one kind of load. A load writes its result only while its number
    /// is current, so a slow answer can't replace a newer one.
    private var connectAttempt = 0
    private var showCount = 0
    private var tableLoad = 0
    private var detailLoad = 0
    private var detailTask: Task<Void, Never>?
    private var logsTask: Task<Void, Never>?
    private var metricsPoll: Task<Void, Never>?
    private var countPoll: Task<Void, Never>?
    private var readOnlyWatch: Task<Void, Never>?
    private let log = Logger(subsystem: "com.coderinserepeat.binnacle", category: "window")

    public init(app: AppModel) {
        self.app = app
    }

    // MARK: - Derived

    /// The filter field's typed text and chips together.
    public var filter: RowFilter {
        RowFilter(text: filterText, labels: labelChips.map(\.selector))
    }

    /// The rows after the text filter and the sort.
    public var rows: [ResourceTable.Row] {
        var filtered = table
        filtered.rows = filter.apply(to: table.rows)
        return filtered.sortedRows(by: sort)
    }

    /// Turns typed `-l <selector>` text into a chip and clears the field. The filter field calls
    /// this on Return. Other text stays as it is.
    public func commitFilter() async {
        guard let selector = RowFilter.labelSelector(in: filterText) else { return }
        filterText = ""
        let chip = LabelChip(selector)
        if !labelChips.contains(chip) { await setLabelChips(labelChips + [chip]) }
    }

    /// Replaces the chips and lists the type again, because the server applies label selectors.
    public func setLabelChips(_ chips: [LabelChip]) async {
        guard chips != labelChips else { return }
        labelChips = chips
        await reload()
    }

    /// Whether wide mode is on for the type on screen. Each type has its own setting, so a table of
    /// one Deployment's pods uses the Pods setting.
    public var isWide: Bool {
        currentType.map { app.settings.wideTypes.contains($0.id) } ?? false
    }

    public var showsNamespaceColumn: Bool {
        guard case .resource(let type) = destination else { return false }
        // An Argo CD Application can install objects in several namespaces.
        if type == .releaseObject { return table.rows.contains { $0.namespace != nil && $0.namespace != listNamespace } }
        return type.namespaced && listNamespace == nil
    }

    /// The namespace the table lists. Inside a scope it's the owner's, whatever the namespace
    /// picker shows. Nil lists every namespace.
    public var listNamespace: String? {
        if let scope = scopes.last { scope.children.namespace } else { namespace.name }
    }

    /// The sidebar's selection. While the table shows an owner's children, it's the type the user
    /// started from.
    public var sidebarDestination: Destination? {
        scopes.first.map { .resource($0.parentType) } ?? destination
    }

    /// What Return opens on the selected row, such as its pods, or nil when it opens Describe.
    public var selectedChildKind: ChildKind? {
        selectedRow.flatMap(childKind(of:))
    }

    /// Returns what Return opens on a row, or nil when Return opens Describe.
    public func childKind(of row: ResourceTable.Row) -> ChildKind? {
        guard let type = type(of: row), let kind = ChildKind(of: type, row: row, in: table), kind.type(in: types) != nil else { return nil }
        return kind
    }

    /// Returns the managed release in a row, or nil when the table lists something else.
    public func release(in row: ResourceTable.Row) -> Release? {
        guard currentType == .managedRelease else { return nil }
        return releases.releases.first { $0.id.namespace == row.namespace && $0.id.name == row.name }
    }

    public var selectedRelease: Release? { selectedRow.flatMap(release(in:)) }

    /// The tabs of the selected row's page.
    public var detailTabs: [DetailTab] { selectedRelease == nil ? DetailTab.object : DetailTab.release }

    /// The object or managed release that the detail page shows, or would show if the user opened
    /// it.
    public var pageRef: ObjectRef? { shownRef ?? selectedRelease.map(ObjectRef.init) }

    /// Whether Return shows another table, such as a Deployment's pods or a release's objects.
    public func opensTable(_ row: ResourceTable.Row) -> Bool {
        childKind(of: row) != nil || release(in: row) != nil
    }

    /// Returns the title of what Return opens on a row: "Pods", "Jobs", "Objects", or "Describe".
    public func openTitle(for row: ResourceTable.Row?) -> String {
        if let row, release(in: row) != nil { return ResourceType.releaseObject.title }
        return row.flatMap(childKind(of:))?.type(in: types)?.title ?? WindowAction.describe.title
    }

    public var currentType: ResourceType? {
        if case .resource(let type) = destination { type } else { nil }
    }

    /// Returns the type of a row's object. Nil for a managed release, which isn't an object, and for an
    /// object whose type the cluster doesn't serve.
    public func type(of row: ResourceTable.Row) -> ResourceType? {
        if let type = row.type { return type }
        return currentType == .managedRelease || currentType == .releaseObject ? nil : currentType
    }

    /// The selected row, if the filter shows it. Actions never run on a row that isn't on screen.
    public var selectedRow: ResourceTable.Row? {
        selection.flatMap { id in rows.first { $0.id == id } }
    }

    /// The object on the detail page. During an edit it's the edited object, even if the filter hides
    /// its row or the object is gone.
    public var shownRef: ObjectRef? { edit?.target ?? selectedRef }

    /// The object in the selected row. Nil when the row has no type.
    public var selectedRef: ObjectRef? {
        guard let row = selectedRow, let type = type(of: row) else { return nil }
        return ObjectRef(type: type, namespace: row.namespace, name: row.name)
    }

    public var isReadOnly: Bool {
        context.map { app.settings.isReadOnly($0.name) } ?? false
    }

    /// Returns the counts for the pinned types, the managed releases, and the type on screen, keyed by type ID. The counts
    /// in `counted` for other types are stale, so this leaves them out. The poll lists only pinned
    /// types, because listing every type would take one call per type.
    public var counts: [String: TypeCount] {
        let pinned = Set(app.settings.pinnedTypes)
        return counted.filter { id, _ in pinned.contains(id) || id == currentType?.id || id == ResourceType.managedRelease.id }
    }

    public var pinnedTypes: [ResourceType] {
        app.settings.pinnedTypes.compactMap { id in types.first { $0.id == id } }
    }

    /// Groups the unpinned types by API group. A pinned type appears only in the Pinned section,
    /// so the sidebar shows one row for it and highlights only that row when it's selected.
    public var groups: [ResourceGroup] {
        let pinned = Set(app.settings.pinnedTypes)
        return ResourceGroup.sections(for: types.filter { !pinned.contains($0.id) })
    }

    public var activeCluster: (any ClusterClient)? { cluster }

    // MARK: - Connecting

    /// Connects the window to a context, replacing any connection it has.
    public func connect(to context: ContextInfo) async {
        guard await leaveEdit() else { return }
        await disconnect()
        let attempt = connectAttempt
        self.context = context
        connection = .connecting
        namespace = context.namespace.map(NamespaceChoice.named) ?? .all
        app.settings.lastContext = context.name

        do {
            let cluster = try await app.connect(to: context)
            async let version = cluster.serverVersion()
            async let types = cluster.resourceTypes()
            let (loadedTypes, loadedVersion) = try await (types, version)
            let loadedNamespaces = (try? await cluster.namespaces()) ?? []
            // The user picked another context while this one was connecting.
            guard attempt == connectAttempt else { return }
            self.cluster = cluster
            self.types = loadedTypes
            namespaces = loadedNamespaces
            clusterVersion = loadedVersion
            connection = .connected(version: loadedVersion)
        } catch let reason as SignInRequired {
            guard attempt == connectAttempt else { return }
            connection = .needsSignIn(reason.localizedDescription)
            return
        } catch {
            guard attempt == connectAttempt else { return }
            log.error("connect to \(context.name, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
            connection = .failed(error.localizedDescription)
            return
        }

        watchReadOnly()
        if let first = pinnedTypes.first ?? types.first {
            await show(.resource(first))
        }
        startCountPoll()
    }

    /// Signs in to the context's OIDC provider and connects. `openPage` shows the sign-in page, and
    /// throws a `CancellationError` when the user closes it.
    public func signIn(openPage: @MainActor (_ page: URL, _ scheme: String) async throws -> URL) async {
        guard case .needsSignIn = connection, let context else { return }
        let attempt = connectAttempt
        do {
            try await app.signIn(to: context, openPage: openPage)
        } catch is CancellationError {
            return
        } catch {
            guard attempt == connectAttempt else { return }
            log.error("sign-in for \(context.name, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
            connection = .needsSignIn(error.localizedDescription)
            return
        }
        // The user picked another context while the page was open.
        guard attempt == connectAttempt else { return }
        if cluster == nil {
            await connect(to: context)
        } else {
            // The sign-in expired while the window was connected, so this resumes with the same table
            // and namespace.
            connection = .connected(version: clusterVersion)
            await resume()
        }
    }

    /// Leaves the context. The client stays open: `AppModel` shares it with other windows and
    /// with port-forwards, and closes it when the app quits.
    public func disconnect() async {
        connectAttempt += 1
        showCount += 1
        watch?.cancel()
        scheduledReload?.cancel()
        scheduledReload = nil
        metricsPoll?.cancel()
        countPoll?.cancel()
        readOnlyWatch?.cancel()
        logsTask?.cancel()
        logs.close()
        shell.close()
        answerDiscard(false)
        counted = [:]
        releases = .empty
        recordCharts = [:]
        cluster = nil
        types = []
        namespaces = []
        listed = .empty
        usage = nil
        clearCommandFilter()
        destination = nil
        scopes = []
        detail = nil
        selection = nil
        // A sheet that stayed open would act on the next cluster.
        sheet = nil
        connection = .idle
    }

    /// Reloads the contexts after the app added, replaced, or removed some. If this window uses one of
    /// them, or has no connection, it connects again.
    public func contextsChanged(_ names: Set<String>) async {
        let isAffected = context.map { names.contains($0.name) } ?? false
        if isAffected {
            await disconnect()
            context = nil
        }
        for name in names { await app.closeClient(for: name) }
        app.reloadKubeconfig()
        guard connection == .idle else { return }
        if let next = app.initialContext { await connect(to: next) }
    }

    /// Reloads the table and reads followed logs again after the app returns from the background.
    /// iOS closes the app's connections while the app is in the background. The table's watch waits
    /// before it reconnects, so reloading updates the table sooner. If the window's connection had
    /// failed, this connects to the context again instead. A shell can't resume. The Shell tab shows
    /// why the shell ended and has a Reconnect button.
    public func resume() async {
        switch connection {
        case .idle, .connecting, .needsSignIn: return
        case .failed:
            if let context { await connect(to: context) }
        case .connected:
            await reload()
            logs.resume()
        }
    }

    // MARK: - Navigating

    /// Shows a type's full table, or the port-forwards, and leaves any scope.
    public func show(_ destination: Destination) async {
        guard destination != self.destination || !scopes.isEmpty, await leaveEdit() else { return }
        scopes = []
        clearCommandFilter()
        await present(destination)
    }

    /// Clears the filter that `:flux` or `:argocd` filled in, because it would hide the rows of every
    /// other table.
    private func clearCommandFilter() {
        if currentType == .managedRelease, Command.releaseFilters.values.contains(filterText) { filterText = "" }
    }

    /// Opens the selected row's children, such as a Deployment's pods, in place of the table.
    /// When the owner has no selector, such as a Service without one, this opens Describe.
    public func openChildren() async {
        guard let ref = selectedRef, let kind = selectedChildKind, let cluster, case .resource(let type) = destination else { return }
        let object: JSONValue
        do {
            object = try await cluster.object(ref)
        } catch {
            notice = "Can't open \(ref.title): \(error.localizedDescription)"
            return
        }
        // The user moved on while the object loaded.
        guard ref == selectedRef else { return }
        guard let children = ChildList(of: ref, object: object, kind: kind, types: types) else {
            detail = .describe
            return
        }

        guard await leaveEdit() else { return }
        await enter(children, from: ref, by: .children, leaving: type)
    }

    /// Shows the objects that the selected release installed, in place of the table.
    public func openRelease() async {
        guard let release = selectedRelease else { return }
        let children = ChildList(type: .releaseObject, namespace: release.id.namespace, match: .release)
        await enter(children, from: ObjectRef(release), by: .release(release), leaving: .managedRelease)
    }

    /// The selected row's owners, which ⇧J offers. Empty when no row is selected.
    public var selectedOwners: [OwnerReference] {
        selectedRow?.owners ?? []
    }

    /// Jumps to the selected row's owner, if it has one. With several owners, opens the command
    /// palette on `owner `, where the owners are listed controller first.
    public func jumpToOwner() async {
        switch selectedOwners.count {
        case 0: return
        case 1: await jump(to: selectedOwners[0])
        default: commandText = "owner "
        }
    }

    /// Shows one of the selected row's owners, such as a pod's ReplicaSet, alone in its type's
    /// table. Leaving the scope returns to the row. A managed release's owner is the Argo CD Application
    /// or Flux HelmRelease that installs it.
    public func jump(to owner: OwnerReference) async {
        let release = selectedRelease
        guard let ref = selectedRef ?? release.map(ObjectRef.init), case .resource(let type) = destination else { return }
        guard let ownerType = owner.type(in: types) else {
            notice = "The cluster doesn't serve the \(owner.kind) type."
            return
        }
        guard await leaveEdit() else { return }
        // A namespaced owner is in the row's namespace. A cluster-scoped owner, such as a mirror
        // pod's Node, has no namespace. A managed release's owner can be in any namespace.
        let namespace = release == nil ? ref.namespace : release?.source?.namespace
        let children = ChildList(type: ownerType, namespace: ownerType.namespaced ? namespace : nil, match: .fields("metadata.name=\(owner.name)"))
        await enter(children, from: ref, by: .owner(owner), leaving: type)
    }

    /// Saves the state of the table of `type` in a new scope, then shows `children`. Leaving the
    /// scope restores the saved table.
    private func enter(_ children: ChildList, from ref: ObjectRef, by entry: Scope.Entry, leaving type: ResourceType) async {
        let state = TableState(type: type, selection: selection, filterText: filterText, labelChips: labelChips, sort: sort)
        scopes.append(Scope(origin: ref, entry: entry, children: children, parent: state))
        filterText = ""
        labelChips = []
        await present(.resource(children.type))
    }

    /// Leaves scopes until `depth` remain, and restores the selection, filter, and sort of the
    /// table the user returns to.
    public func leaveScopes(keeping depth: Int) async {
        guard scopes.indices.contains(depth), await leaveEdit() else { return }
        let parent = scopes[depth].parent
        scopes.removeSubrange(depth...)
        filterText = parent.filterText
        labelChips = parent.labelChips
        await present(.resource(parent.type), restoring: parent)
    }

    private func present(_ destination: Destination, restoring state: TableState? = nil) async {
        // A reload the old table's watch scheduled would replace this table's first load, and the
        // restored selection with it.
        scheduledReload?.cancel()
        scheduledReload = nil
        showCount += 1
        let shown = showCount
        self.destination = destination
        detail = nil
        listed = .empty
        releases = .empty
        requestedRecords = []
        releaseContents = nil
        usage = nil
        tableProblem = nil
        selection = nil
        sort = state?.sort
        watch?.cancel()
        metricsPoll?.cancel()
        guard case .resource(let type) = destination, let cluster else { return }

        await reload()
        // The user moved on while the table loaded, and that call starts its own watch. A
        // namespace change shows the same destination again, so only the count tells them apart.
        guard shown == showCount else { return }
        // The first row is selected so the keyboard works at once, as it does in k9s. Returning
        // from a scope selects the row the user opened, if it's still there.
        if selection == nil {
            let restored = state?.selection.flatMap { id in rows.contains { $0.id == id } ? id : nil }
            selection = restored ?? rows.first?.id
        }

        let stream = if case .release(let release) = scopes.last?.entry {
            cluster.changes(in: release)
        } else if type == .managedRelease {
            cluster.releaseChanges(namespace: listNamespace)
        } else {
            cluster.changes(type, namespace: listNamespace, labelSelector: nil)
        }
        watch?.cancel()
        watch = Task { [weak self] in
            for await _ in stream { self?.scheduleReload() }
        }
        await startMetricsPoll(for: type, cluster: cluster, show: shown)
    }

    /// Whether discovery listed the metrics API.
    public var servesMetrics: Bool {
        types.contains { $0.group == Metrics.group }
    }

    /// Fetches usage for a Pods or Nodes table now, then every 15 seconds until the window shows
    /// something else. A failed fetch hides the usage columns until a fetch succeeds.
    private func startMetricsPoll(for type: ResourceType, cluster: any ClusterClient, show: Int) async {
        guard let kind = MeteredKind(type), servesMetrics else { return }
        let namespace = listNamespace

        func fetch() async -> [String: ComputeAmounts]? {
            do {
                return try await cluster.usage(of: kind, namespace: namespace)
            } catch {
                log.notice("metrics for \(kind.resource, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
                return nil
            }
        }

        let first = await fetch()
        guard show == showCount else { return }
        usage = first
        metricsPoll?.cancel()
        metricsPoll = Task { [weak self] in
            while true {
                try? await Task.sleep(for: .seconds(15))
                guard !Task.isCancelled else { return }
                let fresh = await fetch()
                guard !Task.isCancelled else { return }
                self?.usage = fresh
            }
        }
    }

    private func mergeUsage() {
        if let usage, let kind = currentType.flatMap(MeteredKind.init) {
            table = listed.adding(usage: usage, for: kind)
        } else {
            table = listed
        }
    }

    /// Changes the namespace. Inside a scope, this returns to the type the user started from,
    /// because the owner may not be in the new namespace.
    public func setNamespace(_ choice: NamespaceChoice) async {
        guard choice != namespace, await leaveEdit() else { return }
        namespace = choice
        counted = [:]
        let current = sidebarDestination
        destination = nil
        if let current { await show(current) }
        startCountPoll()
    }

    /// Counts the pinned types now, then every 60 seconds until the namespace or context changes.
    private func startCountPoll() {
        countPoll?.cancel()
        countPoll = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refreshCounts()
                try? await Task.sleep(for: .seconds(60))
            }
        }
    }

    /// Passes the context's read-only setting to the shell now and each time it changes, until the
    /// window disconnects.
    private func watchReadOnly() {
        readOnlyWatch?.cancel()
        let refusals = Observations { [weak self] in self?.readOnlyRefusal }
        readOnlyWatch = Task { [weak self] in
            for await refusal in refusals {
                guard let self else { return }
                await shell.setReadOnly(refusal)
            }
        }
    }

    /// Counts the managed releases and each pinned type's objects in the current namespace. If listing a type fails, the
    /// type's last count stays in `counted`.
    public func refreshCounts() async {
        guard let cluster else { return }
        let attempt = connectAttempt
        let namespace = namespace
        for type in pinnedTypes {
            guard let table = try? await cluster.table(type, namespace: namespace.name, labelSelector: nil, fieldSelector: nil) else { continue }
            guard !Task.isCancelled, attempt == connectAttempt, namespace == self.namespace else { return }
            counted[type.id] = TypeCount(table)
        }
        guard let list = try? await cluster.releases(namespace: namespace.name, labelSelector: nil),
              !Task.isCancelled, attempt == connectAttempt, namespace == self.namespace else { return }
        counted[ResourceType.managedRelease.id] = TypeCount(list.table())
    }

    /// Pins or unpins the type. After it pins a type, it counts the pinned types right away
    /// instead of waiting for the next poll.
    public func togglePin(_ type: ResourceType) async {
        app.settings.togglePin(type.id)
        if app.settings.pinnedTypes.contains(type.id) { await refreshCounts() }
    }

    /// Fetches the table again. Keeps the old rows on screen until the new ones arrive.
    public func reload() async {
        guard case .resource(let type) = destination, let cluster else { return }
        tableLoad += 1
        let load = tableLoad
        isLoading = true
        let scope = scopes.last
        // The scope's selector and the filter's chips must both match.
        let labels = [scope?.children.labelSelector, filter.labelSelector].compactMap(\.self).joined(separator: ",")
        do {
            let labelSelector = labels.isEmpty ? nil : labels
            let list = type == .managedRelease ? try await cluster.releases(namespace: listNamespace, labelSelector: labelSelector) : nil
            var contents: ReleaseContents?
            var fresh: ResourceTable
            if let list {
                fresh = list.table(recordCharts: recordCharts)
            } else if case .release(let release) = scope?.entry {
                let found = try await cluster.contents(of: release, types: types, known: releaseContents)
                fresh = try await cluster.table(of: found, in: release, types: types, labelSelector: labelSelector)
                contents = found
            } else {
                fresh = try await cluster.table(type, namespace: listNamespace, labelSelector: labelSelector, fieldSelector: scope?.children.fieldSelector)
            }
            if let scope { fresh.rows = fresh.rows.filter(scope.children.contains) }
            // A newer load started for a later type, namespace, label selector, or scope, so this
            // result is stale.
            guard load == tableLoad, case .resource(type) = destination else { return }
            isLoading = false
            // Read from the whole table, because the filter can hide the selected row.
            let shown = selection.flatMap { id in table.rows.first { $0.id == id } }
                .map { row in ObjectRef(type: self.type(of: row) ?? type, namespace: row.namespace, name: row.name) }
            if fresh != listed { listed = fresh }
            if let list {
                showReleases(list)
                // An upgrade adds a revision to the open page's history.
                if let shown = releasePage?.release, let release = selectedRelease,
                   (release.id, release.manager) != (shown.id, shown.manager) || release.history != shown.history {
                    startDetailLoad()
                }
            }
            if let contents {
                if let problem = contents.problem, problem != releaseContents?.problem { notice = problem }
                releaseContents = contents
            }
            // With a label selector or a scope, the list returns only matching objects, so its row
            // count is lower than the type's total.
            if labelChips.isEmpty, scope == nil { counted[type.id] = TypeCount(fresh) }
            tableProblem = nil
            lastUpdated = .now
            if let selection, !fresh.rows.contains(where: { $0.id == selection }) {
                // Moving an open detail page to another row would show a different object with no
                // warning, so the page closes instead. A new label selector can also drop the row,
                // so the notice doesn't claim the object is gone.
                // The page stays open for a changed draft, so the user can copy it.
                if edit?.hasChanges != true {
                    if detail != nil {
                        detail = nil
                        if let shown { notice = "\(shown.title) is no longer in the table." }
                    }
                    self.selection = rows.first?.id
                }
            }
        } catch {
            guard load == tableLoad, case .resource(type) = destination else { return }
            isLoading = false
            tableProblem = error.localizedDescription
            // The sign-in expired while the window was connected.
            if let reason = error as? SignInRequired { connection = .needsSignIn(reason.localizedDescription) }
        }
        // The check is another request, so it runs on its own and the table doesn't wait for it.
        if let scope = scopes.last, scope.entry == .children, !scope.originDeleted { Task { await checkOrigin() } }
    }

    /// Shows a notice when the list is incomplete, and reads charts from Helm records when labels
    /// don't name them. The notice appears only when the problem changes. Otherwise, every change
    /// in the cluster would reload the table and show it again.
    private func showReleases(_ list: ReleaseList) {
        if let problem = list.problem, problem != releases.problem { notice = problem }
        releases = list
        let revisions = list.revisionsWithUnknownCharts.filter { recordCharts[$0] == nil && requestedRecords.insert($0).inserted }
        guard !revisions.isEmpty, let cluster else { return }
        let shown = showCount
        // A record can be close to 1 MB, so this reads one at a time while the table is on screen.
        Task {
            for revision in revisions {
                do {
                    let chart = try await cluster.chart(inRecord: revision.record)
                    guard shown == showCount else { return }
                    recordCharts[revision] = chart
                    listed = releases.table(recordCharts: recordCharts)
                } catch {
                    guard shown == showCount else { return }
                    log.notice("reading \(revision.record.path, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
                }
            }
        }
    }

    /// Marks the innermost scope's origin as deleted when the server returns 404 for it, and shows
    /// a notice. The scope stays, and its table empties as the origin's children go away.
    private func checkOrigin() async {
        guard let scope = scopes.last, !scope.originDeleted, let cluster else { return }
        do {
            _ = try await cluster.object(scope.origin)
        } catch TransportError.status(404, _) {
            guard scopes.last == scope else { return }
            scopes[scopes.count - 1].originDeleted = true
            notice = "\(scope.origin.title) was deleted."
        } catch {
            // Any other error leaves the origin's state unknown, so the scope stays as it is.
        }
    }

    /// Reloads soon. Watch events arrive in bursts, such as one per pod during a rollout, so
    /// events within the wait share one reload.
    private func scheduleReload() {
        guard scheduledReload == nil else { return }
        scheduledReload = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            self?.scheduledReload = nil
            if !Task.isCancelled { await self?.reload() }
        }
    }

    /// Moves the selection up or down the visible rows, stopping at the ends.
    public func moveSelection(by delta: Int) {
        let rows = rows
        guard !rows.isEmpty else { return }
        let current = rows.firstIndex { $0.id == selection } ?? (delta > 0 ? -1 : rows.count)
        let next = rows[min(max(current + delta, 0), rows.count - 1)].id
        // At the first or last row, `next` can be the current selection. Stop here so the model
        // doesn't ask about the draft.
        guard next != selection else { return }
        afterLeavingEdit { [self] in selection = next }
    }

    /// Selects a row, then runs `action`. If the user has changed the draft of another row's object,
    /// asks whether to discard the draft first. If the user keeps the draft, the selection stays the
    /// same and `action` doesn't run.
    public func select(_ id: ResourceTable.Row.ID, then action: @escaping @MainActor () -> Void) {
        guard id != selection else { return action() }
        afterLeavingEdit { [self] in
            // The row can disappear while the confirmation dialog is open.
            guard rows.contains(where: { $0.id == id }) else { return }
            selection = id
            action()
        }
    }

    // MARK: - Commands

    /// Closes the command palette and returns keyboard focus to the detail page, or to the table
    /// when no page is open.
    public func closeCommandPalette() {
        commandText = nil
        focusContent()
    }

    /// Closes the command palette and runs its line. It requests focus only after the command
    /// runs, because most commands close the detail page and show a table.
    public func submitCommand(_ line: String) async {
        commandText = nil
        await run(command: line)
        focusContent()
    }

    private func focusContent() {
        focusRequest = detail == nil ? .table : .detail
    }

    /// Runs a line from the command palette.
    public func run(command text: String) async {
        switch Command.parse(text, types: types) {
        case .resource(let type, let namespace):
            await open(type, in: namespace)
        case .releases(let filter, let namespace):
            await open(.managedRelease, in: namespace, filter: filter)
        case .context(let name):
            if let context = app.contexts.first(where: { $0.name == name }) {
                await connect(to: context)
                notice = nil
            } else {
                notice = "No context is called \(name)."
            }
        case .namespace(let choice):
            if let name = choice.name, !namespaces.isEmpty, !namespaces.contains(name) {
                notice = "No namespace is called \(name)."
            } else {
                notice = nil
                await setNamespace(choice)
            }
        case .forwards:
            #if os(macOS)
            await show(.forwards)
            notice = nil
            #else
            notice = "Port forwarding works only in the Mac app."
            #endif
        case .owner(let name):
            let owners = selectedOwners
            // A bare `owner` jumps to the row's owner only when the row has exactly one.
            let match = name.isEmpty
                ? (owners.count == 1 ? owners.first : nil)
                : owners.first { $0.commandName.caseInsensitiveCompare(name) == .orderedSame }
            if let match {
                notice = nil
                await jump(to: match)
            } else {
                notice = name.isEmpty ? "Pick an owner: owner <Kind>/<name>." : "The selected row has no owner called \(name)."
            }
        case .unknown(let message):
            notice = message
        }
    }

    /// Shows a type's table, in a namespace if the command names one. A non-nil `filter` replaces the
    /// filter text.
    private func open(_ type: ResourceType, in namespace: NamespaceChoice?, filter: String? = nil) async {
        // This can change both the namespace and the type, so ask about the draft once, before either
        // change.
        let changesNamespace = type.namespaced && namespace != nil && namespace != self.namespace
        if changesNamespace || destination != .resource(type) || !scopes.isEmpty {
            guard await leaveEdit() else { return }
        }
        // The table can show a notice of its own as it loads, so this clears the old one first.
        notice = nil
        if let namespace, type.namespaced { await setNamespace(namespace) }
        // Changing the namespace reloads the old table, which can show a notice about that table.
        if destination != .resource(type) { notice = nil }
        if let filter { filterText = filter }
        await show(.resource(type))
    }

    public func completions(for text: String) -> [Completion] {
        let contexts = app.contexts.map(\.name)
        return Array(Command.completions(for: text, types: types, owners: selectedOwners, namespaces: namespaces, contexts: contexts).prefix(8))
    }

    /// Returns the line to run when the user presses Return while `text` is in the command field.
    /// If the user moved to a completion with the arrow keys, the method returns that
    /// completion's line. Otherwise, it returns the first completion's line in these cases:
    ///
    /// - The completion is an owner.
    /// - The text is `ns` or `ctx` followed by all or part of a name.
    /// - The first word doesn't name a type or a managed releases command.
    ///
    /// In every other case, it returns `text`.
    public func commandLine(for text: String, highlighted: Int = 0) -> String {
        guard let completion = completions(for: text)[safe: highlighted] else { return text }
        let words = text.split(separator: " ")
        let completes = switch completion {
        case _ where highlighted > 0: true
        case .owner: true
        case .namespace, .context: words.count > 1
        case .type, .releases:
            Command.releaseFilters[words.first?.lowercased() ?? ""] == nil
                && ResourceType.named(words.first.map(String.init) ?? "", in: types) == nil
        }
        return completes ? completion.line(replacing: text) : text
    }

    /// The text in the iPhone and iPad app's search field. If the new text starts with a
    /// colon, the setter stores the rest in `commandText`. Otherwise, it stores the text in `filterText`.
    public var searchText: String {
        get { commandText.map { ":\($0)" } ?? filterText }
        set {
            if newValue.hasPrefix(":") {
                commandText = String(newValue.dropFirst())
                filterText = ""
            } else {
                commandText = nil
                filterText = newValue
            }
        }
    }

    /// Runs the command in the search field, or turns typed `-l` text into a chip.
    public func submitSearch() async {
        if let commandText { await submitCommand(commandLine(for: commandText)) } else { await commitFilter() }
    }

    // MARK: - Detail page

    /// Loads the open tab's content. The Logs tab streams through ``logs`` instead.
    private func loadDetail() async {
        description = nil
        yaml = nil
        events = nil
        detailProblem = nil
        detailLoad += 1
        let load = detailLoad
        if let release = selectedRelease, let cluster, let context, detail != nil {
            if releasePage?.release.id != release.id { releasePage = ReleaseModel(release: release, cluster: cluster, context: context.name) }
            do {
                try await releasePage?.load(release)
            } catch {
                guard load == detailLoad else { return }
                if releasePage?.revisions.isEmpty == false {
                    notice = "Can't refresh \(release.id.name): \(error.localizedDescription)"
                } else {
                    detailProblem = error.localizedDescription
                }
            }
            return
        }
        releasePage = nil
        guard let ref = shownRef, let cluster, let detail else { return }
        do {
            switch detail {
            case .describe:
                let loaded = ObjectDescription(object: try await cluster.object(ref))
                if load == detailLoad { description = loaded }
            case .yaml:
                let loaded = try await cluster.yaml(ref)
                if load == detailLoad { yaml = loaded }
            case .events:
                let loaded = try await cluster.events(for: ref)
                if load == detailLoad { events = loaded }
            case .logs:
                if !ref.type.hasLogs { detailProblem = "\(ref.type.title) have no logs." }
            case .shell:
                if !ref.type.hasLogs {
                    detailProblem = "\(ref.type.title) have no containers to run a shell in."
                } else if let refusal = readOnlyRefusal {
                    detailProblem = refusal
                }
            case .history, .values, .manifest, .notes: break
            }
        } catch {
            if load == detailLoad { detailProblem = error.localizedDescription }
        }
    }

    private func startDetailLoad() {
        detailTask = Task { await loadDetail() }
    }

    /// Reloads the detail page and returns when the newest loads finish. Logs open at once,
    /// without the 150 ms wait.
    public func refreshDetail() async {
        startDetailLoad()
        startLogsLoad(waiting: .zero)
        while let task = detailTask {
            await task.value
            if task == detailTask { break }
        }
        while let task = logsTask {
            await task.value
            if task == logsTask { break }
        }
    }

    // MARK: - Editing YAML

    /// Returns the reason the user can't edit an object, or nil if they can.
    public func editRefusal(for ref: ObjectRef) -> String? {
        readOnlyRefusal ?? (ref.type.canUpdate ? nil : "\(ref.type.title) can't be edited.")
    }

    /// Opens the YAML tab with a draft of the selection's current YAML, or explains why it can't.
    public func startEdit() async {
        guard edit == nil else {
            detail = .yaml
            return
        }
        guard let ref = selectedRef, let cluster else { return }
        if let refusal = editRefusal(for: ref) {
            notice = refusal
            return
        }
        detail = .yaml
        let attempt = connectAttempt
        do {
            let yaml = try await cluster.yaml(ref)
            // Stop if the user left the object or started another edit while the YAML loaded.
            // Another context can have an object with the same name, so the guard also checks the
            // connection.
            guard attempt == connectAttempt, ref == selectedRef, detail == .yaml, edit == nil else { return }
            notice = nil
            edit = EditModel(target: ref, yaml: yaml, cluster: cluster) { [weak self] in self?.readOnlyRefusal }
        } catch {
            guard attempt == connectAttempt else { return }
            notice = "Can't edit \(ref.title): \(error.localizedDescription)"
        }
    }

    /// Closes the editor and shows the YAML again. Asks first when the draft has changes.
    public func cancelEdit() {
        afterLeavingEdit { [self] in
            // The object may have changed since the tab loaded it.
            startDetailLoad()
            focusRequest = detail == nil ? .table : .detail
        }
    }

    /// Saves the draft after the user confirms the diff.
    public func applyEdit() async {
        guard let edit, await edit.apply() else { return }
        notice = "Applied changes to \(edit.target.title)."
        guard edit === self.edit else { return }
        endEdit()
        startDetailLoad()
        focusRequest = detail == nil ? .table : .detail
        await reload()
    }

    /// Whether the edited object's row is missing from the table, usually because someone deleted
    /// the object.
    public var editedRowIsMissing: Bool {
        edit != nil && !table.rows.contains { $0.id == selection }
    }

    /// Whether the window is asking the user to discard or keep the draft.
    public var isAskingToDiscard: Bool { discardAnswer != nil }

    /// Continues or cancels the action that waits in ``leaveEdit()``.
    public func answerDiscard(_ discard: Bool) {
        discardAnswer?.resume(returning: discard)
        discardAnswer = nil
    }

    /// Ends the edit before the window shows something else. Every action that leaves the object
    /// calls this first, and stops if it returns false. For a changed draft, it returns false if
    /// the user keeps the draft, if the diff is open, or if the server is checking or saving the
    /// draft.
    private func leaveEdit() async -> Bool {
        guard let edit else { return true }
        if edit.hasChanges {
            // Stop while the server checks or saves the draft, or while the diff is open. The user
            // can close the diff with its Cancel button.
            guard case .editing = edit.phase else { return false }
            answerDiscard(false)
            guard await withCheckedContinuation({ discardAnswer = $0 }) else { return false }
        }
        endEdit()
        return true
    }

    /// Runs an action if ``leaveEdit()`` returns true. When there's no edit, the action runs
    /// synchronously.
    func afterLeavingEdit(_ action: @escaping @MainActor () -> Void) {
        guard edit != nil else { return action() }
        Task { if await leaveEdit() { action() } }
    }

    private func endEdit() {
        let rowIsMissing = editedRowIsMissing
        edit = nil
        // The page stayed open only for the edit, so close it and select the first row.
        if rowIsMissing {
            detail = nil
            selection = rows.first?.id
        }
    }

    // MARK: - Logs

    /// Reads the selection's logs while the Logs tab is open, and closes the stream otherwise.
    private func loadLogs() async {
        guard detail == .logs, let ref = shownRef, ref.type.hasLogs, let cluster else {
            logs.close()
            return
        }
        guard ref != logs.target else { return }
        await logs.open(ref, cluster: cluster)
    }

    /// Starts reading logs, and opens or closes the shell, after a wait. After a selection change
    /// the wait is 150 ms, so holding an arrow key opens one stream, for the row where the
    /// selection stops, instead of one per row.
    private func startLogsLoad(waiting delay: Duration) {
        logsTask?.cancel()
        logsTask = Task { [weak self] in
            if delay > .zero { try? await Task.sleep(for: delay) }
            guard !Task.isCancelled else { return }
            await self?.loadLogs()
            await self?.loadShell()
        }
    }

    // MARK: - Shell

    /// Opens a shell when the Shell tab shows a new object. The shell stays open on the other tabs
    /// and closes when the detail page closes or moves to another object.
    private func loadShell() async {
        guard detail != nil, let ref = shownRef, ref == shell.target || detail == .shell else {
            shell.close()
            return
        }
        guard detail == .shell, ref != shell.target else { return }
        guard ref.type.hasLogs, readOnlyRefusal == nil, let cluster else {
            shell.close()
            return
        }
        await shell.open(ref, cluster: cluster)
    }

    // MARK: - Changes

    /// Why a read-only context refuses changes and shells, or nil when the context allows them.
    var readOnlyRefusal: String? {
        isReadOnly ? "\(context?.name ?? "This context") is read-only." : nil
    }

    /// Why an action can't run on the selection, or nil when it can.
    public func refusal(for action: PendingAction) -> String? {
        if let readOnlyRefusal { return readOnlyRefusal }
        let type = action.ref.type
        switch action {
        case .delete: return type.canDelete ? nil : "\(type.title) can't be deleted."
        case .restart: return type.canRestart ? nil : "\(type.title) can't be restarted."
        case .scale: return type.scalable ? nil : "\(type.title) can't be scaled."
        }
    }

    /// Asks the user to confirm a change, or explains why it can't run.
    public func request(_ action: PendingAction) {
        if let refusal = refusal(for: action) {
            notice = refusal
        } else {
            pendingAction = action
        }
    }

    /// Carries out a change the user confirmed. The alert passes the action it showed, because
    /// SwiftUI clears `pendingAction` when the alert closes, before this runs.
    public func confirm(_ action: PendingAction) async {
        guard let cluster else { return }
        pendingAction = nil
        // The context could have been marked read-only while the dialog was open.
        if let refusal = refusal(for: action) {
            notice = refusal
            return
        }
        do {
            switch action {
            case .delete(let ref):
                try await cluster.delete(ref)
                // If the detail page shows the deleted object, return to the table. A changed draft
                // stays open, so the user can copy it.
                if ref == selectedRef, edit?.hasChanges != true { detail = nil }
                notice = "Deleted \(ref.title)."
            case .restart(let ref):
                try await cluster.restart(ref)
                notice = "Restarted \(ref.title)."
            case .scale(let ref, let replicas):
                try await cluster.scale(ref, replicas: replicas)
                notice = "Scaled \(ref.title) to \(replicas)."
            }
            await reload()
        } catch {
            notice = "\(action.verb) failed: \(error.localizedDescription)"
        }
    }

    /// Returns the desired replica count from a row's Ready cell, such as 3 for "2/3". The scale sheet
    /// starts with this count.
    func replicas(of row: ResourceTable.Row) -> Int? {
        guard let index = table.index(ofColumn: "Ready"), let text = row.cells[safe: index]?.text else { return nil }
        return text.split(separator: "/").last.flatMap { Int($0) }
    }
}

extension ObjectRef {
    /// Creates a reference to a managed release. Only Binnacle can use the reference, because the
    /// API server doesn't serve managed releases.
    init(_ release: Release) {
        self.init(type: .managedRelease, namespace: release.id.namespace, name: release.id.name)
    }
}
