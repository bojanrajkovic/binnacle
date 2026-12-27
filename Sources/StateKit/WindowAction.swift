import Foundation
import KubeKit

/// Something the user can ask a window to do, from a key, a menu item, or a context menu.
public enum WindowAction: Hashable, Sendable, CaseIterable {
    /// Opens the selected row's children, such as a Deployment's pods, or Describe on a row that
    /// isn't an owner.
    case open
    /// Leaves the innermost scope and returns to the table it replaced.
    case up
    /// Shows the selected row's owner, such as a pod's ReplicaSet.
    case jumpToOwner
    case describe
    case yaml
    /// Opens the YAML tab with an editable draft.
    case edit
    case logs
    case events
    case shell
    /// Closes the detail page and returns to the table.
    case back
    case delete
    case restart
    case scale
    case portForward
    /// Opens the sheet that copies files to and from the selected pod.
    case transfer
    case focusCommand
    case focusFilter
    case clearFilter
    case reload
    /// Shows or hides the table's wide columns, such as a pod's IP and node.
    case toggleWide
    case moveDown
    case moveUp

    /// The menu title.
    public var title: String {
        switch self {
        case .open: "Open"
        case .up: "Up"
        case .jumpToOwner: "Jump to Owner"
        case .describe: "Describe"
        case .yaml: "YAML"
        case .edit: "Edit YAML"
        case .logs: "Logs"
        case .events: "Events"
        case .shell: "Shell"
        case .back: "Back"
        case .delete: "Delete…"
        case .restart: "Restart…"
        case .scale: "Scale…"
        case .portForward: "Port-Forward…"
        case .transfer: "Transfer Files…"
        case .focusCommand: "Go to Resource…"
        case .focusFilter: "Filter"
        case .clearFilter: "Clear Filter"
        case .reload: "Reload"
        case .toggleWide: "Wide Columns"
        case .moveDown: "Next Row"
        case .moveUp: "Previous Row"
        }
    }

    /// The k9s key for the action, as shown in the hint bar. Nil when only a menu shortcut runs it.
    public var keyHint: String? {
        switch self {
        case .open: "↩"
        case .up: "esc"
        case .jumpToOwner: "⇧J"
        case .describe: "d"
        case .yaml: "y"
        case .edit: "e"
        case .logs: "l"
        case .events: "v"
        case .shell: "s"
        case .back: "esc"
        case .delete: "⌃D"
        case .restart: "r"
        case .scale: "s"
        case .portForward: "⇧F"
        case .transfer: "t"
        case .focusCommand: ":"
        case .focusFilter: "/"
        case .clearFilter: "esc"
        case .moveDown: "j"
        case .moveUp: "k"
        case .toggleWide: "⌃W"
        case .reload: nil
        }
    }

    /// The action a key press means while the table has focus, following k9s. Typing in a text
    /// field never reaches this. As in k9s, `s` opens a shell on pods and scales other types.
    public static func forKey(_ character: Character, control: Bool = false, type: ResourceType? = nil) -> WindowAction? {
        if control {
            return switch character {
            case "d": .delete
            case "w": .toggleWide
            default: nil
            }
        }
        return switch character {
        case "d": .describe
        case "y": .yaml
        case "l": .logs
        case "e": .edit
        case "v": .events
        case "r": .restart
        case "s": type?.isPod == true ? .shell : .scale
        case "F": .portForward
        case "t": .transfer
        case "J": .jumpToOwner
        case ":": .focusCommand
        case "/": .focusFilter
        case "j": .moveDown
        case "k": .moveUp
        default: nil
        }
    }
}

/// A sheet a window presents.
public enum WindowSheet: Identifiable, Equatable, Sendable {
    case scale(ObjectRef, current: Int)
    case portForward(ObjectRef)
    case transfer(ObjectRef)

    public var id: String {
        switch self {
        case .scale(let ref, _): "scale \(ref.path)"
        case .portForward(let ref): "forward \(ref.path)"
        case .transfer(let ref): "transfer \(ref.path)"
        }
    }
}

/// A view that the window should move keyboard focus to.
public enum FocusRequest: Equatable, Sendable {
    case filter
    case table
    case detail
}

/// A port the Port-Forward sheet offers.
public struct ForwardPort: Identifiable, Hashable, Sendable {
    public let number: Int
    public let name: String?
    public var id: Int { number }

    public var title: String { name.map { "\(number) (\($0))" } ?? String(number) }

    public init(number: Int, name: String?) {
        self.number = number
        self.name = name
    }
}

extension WindowModel {
    /// Returns an action's title for the selected row. On a managed release, Describe opens the
    /// History tab, YAML opens Manifest, and Events opens Values.
    public func title(of action: WindowAction) -> String {
        guard selectedRelease != nil else { return action.title }
        return switch action {
        case .describe: DetailTab.history.rawValue
        case .yaml: DetailTab.manifest.rawValue
        case .events: DetailTab.values.rawValue
        default: action.title
        }
    }

    /// Whether an action applies to the current selection. Menus disable the ones that don't.
    public func isEnabled(_ action: WindowAction) -> Bool {
        switch action {
        // Return opens children only from the table.
        case .open: (selectedRef != nil || selectedRow.map(opensTable) == true) && detail == nil
        case .describe, .yaml, .events: pageRef != nil
        case .edit: edit == nil && (selectedRef.map { editRefusal(for: $0) == nil } ?? false)
        case .up: !scopes.isEmpty
        case .jumpToOwner: !selectedOwners.isEmpty && detail == nil
        case .logs: shownRef?.type.hasLogs ?? false
        // Workloads have pods, but `s` scales them, so on a workload the shell opens only from the
        // Shell tab.
        case .shell: shownRef?.type.isPod == true && readOnlyRefusal == nil
        case .back: detail != nil
        case .delete: selectedRef.map { refusal(for: .delete($0)) == nil } ?? false
        case .restart: selectedRef.map { refusal(for: .restart($0)) == nil } ?? false
        case .scale: selectedRef.map { refusal(for: .scale($0, replicas: 0)) == nil } ?? false
        case .portForward: selectedRef?.type.canForward ?? false
        // A read-only context still allows downloads. `TransferModel` refuses the uploads.
        case .transfer: selectedRef?.type.isPod ?? false
        case .clearFilter: !filterText.isEmpty || !labelChips.isEmpty
        case .toggleWide: detail == nil && table.columns.contains(where: \.isWide)
        case .focusCommand, .focusFilter, .reload, .moveDown, .moveUp: true
        }
    }

    public func perform(_ action: WindowAction) {
        switch action {
        case .open:
            if selectedRelease != nil {
                Task { await openRelease() }
            } else if selectedChildKind != nil { Task { await openChildren() } } else { open(.describe) }
        case .up:
            Task {
                let depth = scopes.count
                await leaveScopes(keeping: depth - 1)
                // The editor keeps the focus when the user keeps the draft.
                if edit == nil { focusRequest = .table }
            }
        case .jumpToOwner:
            // A detail page also sends ⇧J here, and the jump works only on the table.
            if isEnabled(.jumpToOwner) { Task { await jumpToOwner() } }
        case .describe: open(selectedRelease == nil ? .describe : .history)
        case .yaml: open(selectedRelease == nil ? .yaml : .manifest)
        case .edit: Task { await startEdit() }
        case .logs: if shownRef != nil { open(.logs) }
        case .events: open(selectedRelease == nil ? .events : .values)
        case .shell:
            if let readOnlyRefusal { notice = readOnlyRefusal } else if shownRef != nil { open(.shell) }
        case .back:
            afterLeavingEdit { [self] in
                detail = nil
                // Popping the page doesn't run the table's onAppear again, which is where it takes focus.
                focusRequest = .table
            }
        case .delete, .restart, .scale:
            if let row = selectedRow { requestChange(action, to: row) }
        case .portForward:
            guard let ref = selectedRef else { return }
            if ref.type.canForward {
                sheet = .portForward(ref)
            } else {
                notice = "Port-forward works on pods and services."
            }
        case .transfer:
            guard let ref = selectedRef else { return }
            if ref.type.isPod { sheet = .transfer(ref) } else { notice = "Transfer Files works on pods." }
        case .focusCommand: if commandText == nil { commandText = "" }
        case .focusFilter: focusRequest = .filter
        case .clearFilter:
            filterText = ""
            if !labelChips.isEmpty {
                labelChips = []
                Task { await reload() }
            }
            focusRequest = .table
        case .reload: Task { await reload() }
        case .toggleWide:
            // Until the table loads, it has no columns, so this can't tell whether the type has wide ones.
            guard detail == nil, let type = currentType, !table.columns.isEmpty else { return }
            if isEnabled(.toggleWide) {
                app.settings.wideTypes.formSymmetricDifference([type.id])
            } else {
                notice = "The \(type.title) table has no wide columns."
            }
        case .moveDown: moveSelection(by: 1)
        case .moveUp: moveSelection(by: -1)
        }
    }

    /// Asks the user to confirm before deleting or restarting a row's object, or asks how many
    /// replicas to scale the object to. This leaves the selection unchanged, so an open detail page
    /// still shows the same object.
    public func requestChange(_ action: WindowAction, to row: ResourceTable.Row) {
        guard let type = type(of: row) else { return }
        let ref = ObjectRef(type: type, namespace: row.namespace, name: row.name)
        switch action {
        case .delete: request(.delete(ref))
        case .restart: request(.restart(ref))
        case .scale:
            // `refusal(for:)` ignores the replica count, so this passes zero.
            if let refusal = refusal(for: .scale(ref, replicas: 0)) {
                notice = refusal
            } else {
                sheet = .scale(ref, current: replicas(of: row) ?? 1)
            }
        default: break
        }
    }

    /// Opens the selection's detail page on a tab, or switches tabs when it is already open.
    private func open(_ tab: DetailTab) {
        guard pageRef != nil else { return }
        detail = tab
    }

    /// The model for a sheet that copies files to and from a pod. Nil when no cluster is connected.
    public func transfer(for ref: ObjectRef) -> TransferModel? {
        activeCluster.map { cluster in
            TransferModel(target: ref, cluster: cluster) { [weak self] in self?.readOnlyRefusal }
        }
    }

    /// The ports a pod or service can forward.
    public func forwardPorts(for ref: ObjectRef) async throws -> [ForwardPort] {
        guard let cluster = activeCluster else { return [] }
        if ref.type.isService {
            return ServicePort.ports(ofService: try await cluster.object(ref)).map { ForwardPort(number: $0.port, name: $0.name) }
        }
        return try await cluster.pods(for: ref).first?.ports.map { ForwardPort(number: $0.number, name: $0.name) } ?? []
    }

    /// Starts a port-forward to the object.
    public func startForward(to ref: ObjectRef, remotePort: Int, localPort: Int) async throws {
        guard let cluster = activeCluster else { return }
        _ = try await app.forwards.start(cluster: cluster, target: ref, remotePort: remotePort, localPort: localPort)
    }
}
