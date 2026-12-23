import BinnacleUI
import ForwardsUI
import KubeKit
import ResourcesUI
import StateKit
import SwiftUI
import TransferUI

/// A window: the sidebar of resource types and the table. A row's detail page slides in over the
/// table, as a pushed page does on iOS.
struct MainView: View {
    @Bindable var model: WindowModel
    @FocusState private var filterFocused: Bool

    var body: some View {
        NavigationSplitView {
            Sidebar(model: model)
                .navigationSplitViewColumnWidth(min: Theme.sidebarMinWidth, ideal: 230)
        } detail: {
            NavigationStack {
                // The empty-state views are only as tall as their text. The frame stretches
                // `content` to the full height so the hint bar stays at the bottom of the window.
                content
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .commandPalette(model, isActive: model.detail == nil)
                    .safeAreaBar(edge: .bottom, spacing: 0) { HintBar(model: model) }
                    .navigationTitle(model.context?.name ?? "Binnacle")
                    .navigationDestination(isPresented: Binding(
                        get: { model.detail != nil },
                        set: { if !$0, model.detail != nil { model.perform(.back) } })
                    ) {
                        DetailPage(model: model)
                            .commandPalette(model)
                            .safeAreaBar(edge: .bottom, spacing: 0) { HintBar(model: model) }
                            .navigationTitle(model.context?.name ?? "Binnacle")
                    }
            }
        }
        // `ContextTitle` draws the title in the toolbar, so this removes the toolbar's own title.
        // The window still has a title, which the Window menu and Mission Control show.
        .toolbar(removing: .title)
        .toolbar { toolbar }
        .searchable(
            text: $model.filterText,
            tokens: Binding(get: { model.labelChips }, set: { chips in Task { await model.setLabelChips(chips) } }),
            placement: .toolbar, prompt: "Filter  /"
        ) { chip in
            Text(chip.selector)
        }
        .onSubmit(of: .search) { Task { await model.commitFilter() } }
        .searchFocused($filterFocused)
        .onChange(of: model.focusRequest) { _, request in
            if request == .filter {
                filterFocused = true
                model.focusRequest = nil
            }
        }
        .alert(
            alertTitle, isPresented: Binding(get: { model.pendingAction != nil }, set: { if !$0 { model.pendingAction = nil } }),
            presenting: model.pendingAction
        ) { action in
            Button(action.verb, role: action.isDestructive ? .destructive : nil) {
                Task { await model.confirm(action) }
            }
            .keyboardShortcut(.defaultAction)
            Button("Cancel", role: .cancel) {}
        } message: { action in
            Text(action.explanation(context: model.context?.name ?? ""))
        }
        .sheet(item: $model.sheet) { sheet in
            switch sheet {
            case .scale(let ref, let current):
                ScaleSheet(target: ref, current: current) { replicas in model.request(.scale(ref, replicas: replicas)) }
            case .portForward(let ref):
                StartForwardSheet(target: ref) {
                    try await model.forwardPorts(for: ref)
                } start: { remote, local in
                    try await model.startForward(to: ref, remotePort: remote, localPort: local)
                    await model.show(.forwards)
                }
            case .transfer(let ref):
                if let transfer = model.transfer(for: ref) { TransferSheet(model: transfer) }
            }
        }
    }

    private var alertTitle: String {
        model.pendingAction.map { "\($0.verb) \($0.ref.title)?" } ?? ""
    }

    @ViewBuilder
    private var content: some View {
        switch model.connection {
        case .idle where model.app.kubeconfigProblem != nil:
            ContentUnavailableView {
                Label("No kubeconfig", systemImage: "doc.questionmark")
            } description: {
                Text(model.app.kubeconfigProblem ?? "")
            } actions: {
                Button("Try Again") {
                    model.app.reloadKubeconfig()
                    if let context = model.app.initialContext { Task { await model.connect(to: context) } }
                }
            }
        case .idle:
            ContentUnavailableView("Choose a context", systemImage: "helm", description: Text("Pick one from the toolbar or the Context menu."))
        case .connecting:
            ProgressView("Connecting to \(model.context?.name ?? "")…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .failed(let problem):
            ContentUnavailableView {
                Label("Can't connect to \(model.context?.name ?? "the cluster")", systemImage: "bolt.horizontal.circle")
            } description: {
                Text(problem)
            } actions: {
                Button("Try Again") {
                    if let context = model.context { Task { await model.connect(to: context) } }
                }
            }
        case .connected:
            switch model.destination {
            case .forwards:
                ForwardsView(store: model.app.forwards)
            case .resource(let type):
                VStack(spacing: 0) {
                    if !model.scopes.isEmpty {
                        ScopeBar(model: model)
                        Divider()
                    }
                    if let problem = model.tableProblem, model.table.rows.isEmpty {
                        ContentUnavailableView("Can't list \(type.title)", systemImage: "exclamationmark.triangle", description: Text(problem))
                            .modifier(EmptyTableKeys(model: model))
                    } else if model.table.rows.isEmpty, !model.isLoading {
                        ContentUnavailableView("No \(type.title)", systemImage: "tray", description: Text(emptyReason(type)))
                            .modifier(EmptyTableKeys(model: model))
                    } else {
                        ResourceTableView(model: model)
                    }
                }
            case nil:
                Color.clear
            }
        }
    }

    private func emptyReason(_ type: ResourceType) -> String {
        if !model.labelChips.isEmpty { return "No object has the labels in the filter." }
        if let scope = model.scopes.last {
            switch scope.entry {
            case .children: return "\(scope.origin.title) has no \(type.title.lowercased())."
            case .owner(let owner): return "\(owner.kind.lowercased())/\(owner.name) no longer exists."
            }
        }
        return type.namespaced && model.namespace != .all ? "Nothing in \(model.namespace.title)." : "The cluster has none."
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            ContextTitle(model: model)
        }
        .sharedBackgroundVisibility(.hidden)

        ToolbarItem(placement: .navigation) {
            Menu {
                Picker("Namespace", selection: Binding(get: { model.namespace }, set: { choice in
                    Task { await model.setNamespace(choice) }
                })) {
                    Text("All namespaces").tag(NamespaceChoice.all)
                    ForEach(model.namespaces, id: \.self) { name in Text(name).tag(NamespaceChoice.named(name)) }
                }
                .pickerStyle(.inline)
            } label: {
                Label(model.namespace.title, systemImage: "square.dashed").labelStyle(.titleAndIcon)
            }
            .help("Namespace")
            .disabled(model.currentType?.namespaced == false)
        }

        ToolbarItem(placement: .principal) {
            CommandPaletteButton(model: model)
        }
    }
}

/// Shows the context name as the window title, with a line under it that says what the window
/// shows. Clicking the name opens a menu of contexts. SwiftUI's `toolbarTitleMenu` is the standard
/// API for this, but on macOS it doesn't show a menu in a split view's toolbar.
private struct ContextTitle: View {
    let model: WindowModel

    var body: some View {
        Menu {
            Picker("Context", selection: Binding(get: { model.context }, set: { context in
                if let context { Task { await model.connect(to: context) } }
            })) {
                ForEach(model.app.contexts) { context in Text(context.name).tag(ContextInfo?.some(context)) }
            }
            .pickerStyle(.inline)
        } label: {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 4) {
                    Text(model.context?.name ?? "No context").font(.headline)
                    Image(systemName: "chevron.down").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                }
                Text(subtitle).font(.caption).foregroundStyle(.secondary)
            }
            .lineLimit(1)
        }
        .menuIndicator(.hidden)
        .buttonStyle(.plain)
        .help("Context")
    }

    private var subtitle: String {
        var parts: [String] = model.isReadOnly ? ["Read-only"] : []
        switch model.destination {
        case .resource(let type) where model.detail != nil:
            parts.append(type.title)
        case .resource(let type):
            let count = model.rows.count == model.table.rows.count ? "\(model.rows.count)" : "\(model.rows.count) of \(model.table.rows.count)"
            let namespace = model.listNamespace.map(NamespaceChoice.named) ?? .all
            parts += [type.title, type.namespaced ? namespace.title : "Cluster", count]
        case .forwards:
            parts.append("Port-Forwards")
        case nil:
            break
        }
        return parts.joined(separator: " · ")
    }
}

extension PendingAction {
    var isDestructive: Bool {
        if case .delete = self { true } else { false }
    }

    /// The confirmation's message. It names the namespace and context, because the same object
    /// name often exists in staging and production.
    func explanation(context: String) -> String {
        let place = [ref.namespace.map { "namespace \($0)" }, "context \(context)"].compactMap(\.self).joined(separator: ", ")
        return switch self {
        case .delete: "This deletes it from \(place). It can't be undone."
        case .restart: "This replaces its pods one by one, in \(place)."
        case .scale(_, let replicas): "This sets it to \(replicas) \(replicas == 1 ? "replica" : "replicas"), in \(place)."
        }
    }
}

/// The strip at the bottom of the window, under both the table and the detail page. It lists the
/// keys that apply and shows the last notice.
struct HintBar: View {
    let model: WindowModel

    /// The hints for each width, widest first. Each narrower list keeps the keys that get around
    /// the window: Filter and Go to Resource on the table, Back and the row keys on a page.
    private static let onTable: [[WindowAction]] = [
        [.open, .up, .jumpToOwner, .describe, .logs, .yaml, .events, .shell, .portForward, .transfer, .scale, .restart, .delete, .focusFilter, .focusCommand],
        [.open, .up, .describe, .logs, .yaml, .events, .focusFilter, .focusCommand],
        [.open, .up, .focusFilter, .focusCommand],
    ]
    private static let onDetail: [[WindowAction]] = [
        [.back, .moveDown, .moveUp, .describe, .yaml, .events, .logs, .shell, .portForward, .transfer, .scale, .restart, .delete],
        [.back, .moveDown, .moveUp, .describe, .yaml, .events, .logs],
        [.back, .moveDown, .moveUp],
    ]

    var body: some View {
        let widths = model.detail == nil ? Self.onTable : Self.onDetail
        HStack(spacing: Theme.pagePadding) {
            if let notice = model.notice {
                Text(notice).font(.callout).lineLimit(1).truncationMode(.tail)
                Spacer()
            } else if model.detail == .shell, model.shell.terminalHasFocus {
                // The terminal receives every key press without the Command modifier, so ⌘[ for
                // Back is the only hint that still works.
                KeyHint("⌘[", WindowAction.back.title)
                Spacer()
            } else {
                ViewThatFits(in: .horizontal) {
                    ForEach(widths.indices, id: \.self) { hints(widths[$0]) }
                }
                Spacer()
            }
            if model.isLoading {
                ProgressView().controlSize(.small)
            } else if let updated = model.lastUpdated, model.currentType != nil {
                Text("Updated \(updated.formatted(date: .omitted, time: .standard))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, Theme.pagePadding)
        .frame(height: 30)
    }

    private func hints(_ actions: [WindowAction]) -> some View {
        HStack(spacing: Theme.pagePadding) {
            // Return's hint shows what Return opens, such as Pods. It appears only on rows that
            // open children, because Describe has its own hint.
            ForEach(actions.filter { model.isEnabled($0) && ($0 != .open || model.selectedChildKind != nil) }, id: \.self) { action in
                if let key = action.keyHint {
                    let title = action == .open ? model.openTitle(for: model.selectedRow) : action.title
                    KeyHint(key, title.replacingOccurrences(of: "…", with: ""))
                }
            }
        }
    }
}

/// The path from the type the user started from to the table on screen, such as
/// `Deployments › checkout-api › Pods`. Clicking a type in the path returns to that type's table.
struct ScopeBar: View {
    let model: WindowModel

    var body: some View {
        HStack(spacing: 6) {
            ForEach(Array(model.scopes.enumerated()), id: \.offset) { depth, scope in
                Button(scope.parentType.title) { Task { await model.leaveScopes(keeping: depth) } }
                    .buttonStyle(.link)
                separator
                Text(scope.origin.name)
                    .strikethrough(scope.originDeleted)
                    .foregroundStyle(scope.originDeleted ? .secondary : .primary)
                    .help(scope.originDeleted ? "\(scope.origin.title) was deleted." : scope.origin.title)
                separator
            }
            Text(model.currentType?.title ?? "").fontWeight(.semibold)
            Spacer()
        }
        .font(.callout)
        .lineLimit(1)
        .truncationMode(.middle)
        .padding(.horizontal, Theme.pagePadding)
        .padding(.vertical, Theme.rowSpacing)
    }

    private var separator: some View {
        Image(systemName: "chevron.right").font(.caption2.weight(.semibold)).foregroundStyle(.tertiary)
    }
}

/// Lets an empty table take the window's keys. Without a table there's nothing focused to
/// receive Esc, so an empty scope, such as a Deployment scaled to zero, couldn't be left by key.
private struct EmptyTableKeys: ViewModifier {
    let model: WindowModel
    @FocusState private var focused: Bool

    func body(content: Content) -> some View {
        content
            .focusable()
            .focusEffectDisabled()
            .focused($focused)
            .windowKeys(model)
            .onAppear { focused = true }
    }
}

/// Asks for a replica count.
struct ScaleSheet: View {
    let target: ObjectRef
    let confirm: (Int) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var replicas: Int

    init(target: ObjectRef, current: Int, confirm: @escaping (Int) -> Void) {
        self.target = target
        self.confirm = confirm
        _replicas = State(initialValue: current)
    }

    var body: some View {
        Form {
            Section("Scale \(target.title)") {
                Stepper(value: $replicas, in: 0...500) {
                    LabeledContent("Replicas") { Text("\(replicas)").font(Theme.data) }
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 360)
        .fixedSize(horizontal: false, vertical: true)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button("Scale…") {
                    dismiss()
                    confirm(replicas)
                }
            }
        }
    }
}
