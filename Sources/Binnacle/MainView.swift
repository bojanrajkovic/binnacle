import BinnacleUI
import ForwardsUI
import KubeKit
import ResourcesUI
import StateKit
import SwiftUI

/// A window: the sidebar of resource types, the table with the logs pane under it, and the
/// inspector.
struct MainView: View {
    @Bindable var model: WindowModel
    @FocusState private var filterFocused: Bool
    @AppStorage("logsPaneHeight") private var logsHeight = 280.0

    var body: some View {
        NavigationSplitView {
            Sidebar(model: model)
                .navigationSplitViewColumnWidth(min: Theme.sidebarMinWidth, ideal: 230)
        } detail: {
            GeometryReader { geometry in
                VStack(spacing: 0) {
                    content
                        .frame(maxHeight: .infinity)
                        .safeAreaInset(edge: .bottom, spacing: 0) { HintBar(model: model) }
                    if model.showsLogs, model.currentType != nil {
                        // The table keeps at least 220 pt, whatever height the pane was dragged to.
                        let range = 120...max(120, Double(geometry.size.height) - 220)
                        ResizeHandle(height: $logsHeight, range: range)
                        LogsPane(model: model)
                            .frame(height: min(max(logsHeight, range.lowerBound), range.upperBound))
                    }
                }
            }
            .inspector(isPresented: $model.showsInspector) {
                    InspectorView(model: model)
                        .inspectorColumnWidth(min: Theme.inspectorMinWidth, ideal: Theme.inspectorIdealWidth, max: 720)
                }
        }
        .navigationTitle(title)
        .navigationSubtitle(subtitle)
        .toolbar { toolbar }
        .searchable(text: $model.filterText, placement: .toolbar, prompt: "Filter  /")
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
            }
        }
    }

    private var title: String {
        switch model.destination {
        case .resource(let type): type.title
        case .forwards: "Port-Forwards"
        case nil: "Binnacle"
        }
    }

    private var subtitle: String {
        guard let context = model.context else { return "" }
        guard case .resource(let type) = model.destination else { return context.name }
        let scope = type.namespaced ? model.namespace.title : "Cluster"
        let count = model.rows.count == model.table.rows.count ? "\(model.rows.count)" : "\(model.rows.count) of \(model.table.rows.count)"
        return "\(context.name) · \(scope) · \(count)"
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
                if let problem = model.tableProblem, model.table.rows.isEmpty {
                    ContentUnavailableView("Can't list \(type.title)", systemImage: "exclamationmark.triangle", description: Text(problem))
                } else if model.table.rows.isEmpty, !model.isLoading {
                    ContentUnavailableView("No \(type.title)", systemImage: "tray", description: Text(emptyReason(type)))
                } else {
                    ResourceTableView(model: model)
                }
            case nil:
                Color.clear
            }
        }
    }

    private func emptyReason(_ type: ResourceType) -> String {
        if RowFilter(model.filterText).labelSelector != nil { return "No object has the labels in the filter." }
        return type.namespaced && model.namespace != .all ? "Nothing in \(model.namespace.title)." : "The cluster has none."
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            Menu {
                Picker("Context", selection: Binding(get: { model.context }, set: { context in
                    if let context { Task { await model.connect(to: context) } }
                })) {
                    ForEach(model.app.contexts) { context in Text(context.name).tag(ContextInfo?.some(context)) }
                }
                .pickerStyle(.inline)
            } label: {
                Label {
                    Text(model.context?.name ?? "No context")
                } icon: {
                    Image(systemName: model.isReadOnly ? "lock.fill" : "helm")
                }
                .labelStyle(.titleAndIcon)
            }
            .help(model.isReadOnly ? "Context: read-only" : "Context")
        }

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
            CommandField(model: model)
        }

        ToolbarItem(placement: .primaryAction) {
            Button("Logs", systemImage: "rectangle.bottomthird.inset.filled") { model.perform(.logs) }
                .help("Show or hide the logs pane")
                .disabled(!model.isEnabled(.logs))
        }

        ToolbarItem(placement: .primaryAction) {
            Button("Inspector", systemImage: "sidebar.trailing") { model.perform(.toggleInspector) }
                .help("Show or hide the inspector")
        }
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

/// The strip under the table: the keys that apply to the selection, and the last notice.
struct HintBar: View {
    let model: WindowModel

    private static let hinted: [WindowAction] = [.logs, .describe, .yaml, .events, .portForward, .scale, .restart, .delete, .focusFilter, .focusCommand]

    var body: some View {
        HStack(spacing: Theme.pagePadding) {
            if let notice = model.notice {
                Text(notice).font(.callout).lineLimit(1).truncationMode(.tail)
                Spacer()
            } else {
                ViewThatFits(in: .horizontal) {
                    hints(Self.hinted)
                    hints(Array(Self.hinted.prefix(5)) + [.focusFilter, .focusCommand])
                    hints([.focusFilter, .focusCommand])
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
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
    }

    private func hints(_ actions: [WindowAction]) -> some View {
        HStack(spacing: Theme.pagePadding) {
            ForEach(actions.filter(model.isEnabled), id: \.self) { action in
                if let key = action.keyHint {
                    KeyHint(key, action.title.replacingOccurrences(of: "…", with: ""))
                }
            }
        }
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
