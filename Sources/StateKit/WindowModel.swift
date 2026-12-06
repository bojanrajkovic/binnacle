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

public enum InspectorTab: String, CaseIterable, Sendable, Identifiable {
    case describe = "Describe"
    case yaml = "YAML"
    case logs = "Logs"
    case events = "Events"

    public var id: String { rawValue }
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
    }

    public let app: AppModel
    public let logs = LogsModel()

    public private(set) var context: ContextInfo?
    public private(set) var connection: Connection = .idle
    public private(set) var types: [ResourceType] = []
    public private(set) var namespaces: [String] = []
    public private(set) var namespace: NamespaceChoice = .all

    public private(set) var destination: Destination?
    public private(set) var table: ResourceTable = .empty
    public private(set) var isLoading = false
    public private(set) var tableProblem: String?
    public private(set) var lastUpdated: Date?

    public var filterText = "" {
        didSet {
            // A label selector is applied by the server, so changing it needs a new list.
            if RowFilter(filterText).labelSelector != RowFilter(oldValue).labelSelector { Task { await reload() } }
        }
    }
    public var sort: TableSort?
    public var selection: ResourceTable.Row.ID? { didSet { if selection != oldValue { Task { await loadInspector() } } } }
    public var inspectorTab: InspectorTab = .describe { didSet { if inspectorTab != oldValue { Task { await loadInspector() } } } }
    /// A hidden inspector loads nothing, so showing it loads the selection.
    public var showsInspector = true { didSet { if showsInspector != oldValue { Task { await loadInspector() } } } }

    public private(set) var description: ObjectDescription?
    public private(set) var yaml: String?
    public private(set) var events: ResourceTable?
    public private(set) var inspectorProblem: String?

    /// A change waiting for confirmation. Setting it shows the dialog.
    public var pendingAction: PendingAction?
    /// The result of the last command or change, shown until the next one.
    public var notice: String?
    public var sheet: WindowSheet?
    /// Set to move keyboard focus. The view clears it once it has moved.
    public var focusRequest: FocusRequest?

    private var cluster: (any ClusterClient)?
    private var watch: Task<Void, Never>?
    private var scheduledReload: Task<Void, Never>?
    private let log = Logger(subsystem: "com.coderinserepeat.binnacle", category: "window")

    public init(app: AppModel) {
        self.app = app
    }

    // MARK: - Derived

    /// The rows after the text filter and the sort.
    public var rows: [ResourceTable.Row] {
        var filtered = table
        filtered.rows = RowFilter(filterText).apply(to: table.rows)
        return filtered.sortedRows(by: sort)
    }

    /// The columns to show: the server's default ones, plus Namespace when the table spans namespaces.
    public var columns: [ResourceTable.Column] {
        table.columns.filter { $0.priority == 0 }
    }

    public var showsNamespaceColumn: Bool {
        guard case .resource(let type) = destination else { return false }
        return type.namespaced && namespace == .all
    }

    public var currentType: ResourceType? {
        if case .resource(let type) = destination { type } else { nil }
    }

    public var selectedRow: ResourceTable.Row? {
        selection.flatMap { id in table.rows.first { $0.id == id } }
    }

    public var selectedRef: ObjectRef? {
        guard let type = currentType, let row = selectedRow else { return nil }
        return ObjectRef(type: type, namespace: row.namespace, name: row.name)
    }

    public var isReadOnly: Bool {
        context.map { app.settings.isReadOnly($0.name) } ?? false
    }

    public var pinnedTypes: [ResourceType] {
        app.settings.pinnedTypes.compactMap { id in types.first { $0.id == id } }
    }

    public var groups: [ResourceGroup] { ResourceGroup.sections(for: types) }

    public var activeCluster: (any ClusterClient)? { cluster }

    // MARK: - Connecting

    /// Connects the window to a context, replacing any connection it has.
    public func connect(to context: ContextInfo) async {
        await disconnect()
        self.context = context
        connection = .connecting
        namespace = context.namespace.map(NamespaceChoice.named) ?? .all
        app.settings.lastContext = context.name

        do {
            let cluster = try await app.connect(to: context)
            self.cluster = cluster
            async let version = cluster.serverVersion()
            async let types = cluster.resourceTypes()
            self.types = try await types
            connection = .connected(version: try await version)
            namespaces = (try? await cluster.namespaces()) ?? []
        } catch {
            log.error("connect to \(context.name, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
            connection = .failed(error.localizedDescription)
            return
        }

        if let first = pinnedTypes.first ?? types.first {
            await show(.resource(first))
        }
    }

    public func disconnect() async {
        watch?.cancel()
        scheduledReload?.cancel()
        logs.stop()
        if let cluster { await cluster.shutdown() }
        cluster = nil
        types = []
        namespaces = []
        table = .empty
        destination = nil
        selection = nil
        connection = .idle
    }

    // MARK: - Navigating

    public func show(_ destination: Destination) async {
        guard destination != self.destination else { return }
        self.destination = destination
        table = .empty
        tableProblem = nil
        selection = nil
        sort = nil
        watch?.cancel()
        guard case .resource(let type) = destination, let cluster else { return }

        await reload()
        // The first row is selected so the keyboard works at once, as it does in k9s.
        if selection == nil { selection = rows.first?.id }

        let stream = cluster.changes(type, namespace: namespace.name)
        watch = Task { [weak self] in
            for await _ in stream { self?.scheduleReload() }
        }
    }

    public func setNamespace(_ choice: NamespaceChoice) async {
        guard choice != namespace else { return }
        namespace = choice
        let current = destination
        destination = nil
        if let current { await show(current) }
    }

    /// Fetches the table again. Keeps the old rows on screen until the new ones arrive.
    public func reload() async {
        guard case .resource(let type) = destination, let cluster else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            let fresh = try await cluster.table(type, namespace: namespace.name, labelSelector: RowFilter(filterText).labelSelector)
            // A slow response for a type the user has since left must not replace the current table.
            guard case .resource(type) = destination else { return }
            if fresh != table { table = fresh }
            tableProblem = nil
            lastUpdated = .now
            if let selection, !fresh.rows.contains(where: { $0.id == selection }) { self.selection = rows.first?.id }
        } catch {
            guard case .resource(type) = destination else { return }
            tableProblem = error.localizedDescription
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
        selection = rows[min(max(current + delta, 0), rows.count - 1)].id
    }

    // MARK: - Commands

    /// Runs a line from the command field.
    public func run(command text: String) async {
        switch Command.parse(text, types: types) {
        case .resource(let type, let namespace):
            if let namespace, type.namespaced { await setNamespace(namespace) }
            await show(.resource(type))
            notice = nil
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
                await setNamespace(choice)
                notice = nil
            }
        case .forwards:
            await show(.forwards)
            notice = nil
        case .unknown(let message):
            notice = message
        }
    }

    public func completions(for text: String) -> [ResourceType] {
        Array(Command.completions(for: text, types: types).prefix(8))
    }

    // MARK: - Inspector

    private func loadInspector() async {
        description = nil
        yaml = nil
        events = nil
        inspectorProblem = nil
        guard let ref = selectedRef, let cluster, showsInspector else {
            logs.stop()
            return
        }
        if inspectorTab != .logs { logs.stop() }
        do {
            switch inspectorTab {
            case .describe:
                let loaded = ObjectDescription(object: try await cluster.object(ref))
                if ref == selectedRef { description = loaded }
            case .yaml:
                let loaded = try await cluster.yaml(ref)
                if ref == selectedRef { yaml = loaded }
            case .events:
                let loaded = try await cluster.events(for: ref)
                if ref == selectedRef { events = loaded }
            case .logs:
                if ref.type.hasLogs {
                    await logs.open(ref, cluster: cluster)
                } else {
                    logs.stop()
                    inspectorProblem = "\(ref.type.title) have no logs."
                }
            }
        } catch {
            if ref == selectedRef { inspectorProblem = error.localizedDescription }
        }
    }

    public func refreshInspector() async {
        await loadInspector()
    }

    // MARK: - Changes

    /// Why an action can't run on the selection, or nil when it can.
    public func refusal(for action: PendingAction) -> String? {
        if isReadOnly { return "\(context?.name ?? "This context") is read-only." }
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

    /// Carries out the change the user confirmed.
    public func confirmPendingAction() async {
        guard let action = pendingAction, let cluster else { return }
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

    /// The replica count to pre-fill when scaling the selection, read from its Ready cell ("2/3").
    public var selectedReplicas: Int? {
        guard let row = selectedRow, let index = table.index(ofColumn: "Ready"), let text = row.cells[safe: index]?.text else { return nil }
        return text.split(separator: "/").last.flatMap { Int($0) }
    }
}
