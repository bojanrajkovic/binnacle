import KubeKit
import ResourcesUI
import StateKit
import SwiftUI

/// The cards for the current type, with the namespace, sort, and filter controls.
struct CardsPage: View {
    @Bindable var model: WindowModel
    let isWide: Bool
    /// Runs when the user opens a card or goes to another type's cards.
    var picked: () -> Void = {}
    /// Opens the list of contexts.
    var manageContexts: () -> Void = {}

    var body: some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(.systemGroupedBackground))
            .navigationTitle(model.currentType?.title ?? model.context?.name ?? "Binnacle")
            .navigationSubtitle(subtitle)
            .navigationBarTitleDisplayMode(.inline)
            .searchable(
                text: $model.filterText,
                tokens: Binding(get: { model.labelChips }, set: { chips in Task { await model.setLabelChips(chips) } }),
                prompt: "Filter"
            ) { chip in
                Text(chip.selector)
            }
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .onSubmit(of: .search) { Task { await model.commitFilter() } }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { namespaceMenu }
                ToolbarItem(placement: .topBarTrailing) { sortMenu }
            }
    }

    private var subtitle: String {
        guard let type = model.currentType else { return "" }
        let count = model.rows.count == model.table.rows.count ? "\(model.rows.count)" : "\(model.rows.count) of \(model.table.rows.count)"
        let namespace = model.listNamespace.map(NamespaceChoice.named) ?? .all
        return "\(type.namespaced ? namespace.title : "Cluster") · \(count)"
    }

    private var namespaceMenu: some View {
        Menu("Namespace", systemImage: "square.dashed") {
            Picker("Namespace", selection: Binding(get: { model.namespace }, set: { choice in
                Task { await model.setNamespace(choice) }
            })) {
                Text("All namespaces").tag(NamespaceChoice.all)
                ForEach(model.namespaces, id: \.self) { name in Text(name).tag(NamespaceChoice.named(name)) }
            }
        }
        .disabled(model.currentType?.namespaced != true)
    }

    private var sortMenu: some View {
        Menu("Sort", systemImage: "arrow.up.arrow.down") {
            Picker("Sort By", selection: Binding(get: { model.sort?.column }, set: { column in
                model.sort = column.map { TableSort(column: $0, ascending: model.sort?.ascending ?? true) }
            })) {
                Text("Server Order").tag(String?.none)
                ForEach(model.table.columns) { column in Text(column.name).tag(String?.some(column.name)) }
            }
            if let sort = model.sort {
                Picker("Order", selection: Binding(get: { sort.ascending }, set: { model.sort?.ascending = $0 })) {
                    Text("Ascending").tag(true)
                    Text("Descending").tag(false)
                }
            }
        }
        .disabled(model.currentType == nil)
    }

    @ViewBuilder
    private var content: some View {
        switch model.connection {
        case .idle where model.app.kubeconfigProblem != nil:
            ContentUnavailableView {
                Label("Can't read the contexts", systemImage: "key.slash")
            } description: {
                Text(model.app.kubeconfigProblem ?? "")
            } actions: {
                Button("Try Again") { Task { await model.contextsChanged([]) } }
            }
        case .idle where model.app.contexts.isEmpty:
            ContentUnavailableView {
                Label("No contexts", systemImage: "helm")
            } description: {
                Text("Import a kubeconfig from Files, or open one in Binnacle from another app.")
            } actions: {
                Button("Import Kubeconfig…", action: manageContexts)
            }
        case .idle:
            // The app is about to connect.
            Color.clear
        case .connecting:
            ProgressView("Connecting to \(model.context?.name ?? "")…")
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
            if let type = model.currentType {
                VStack(spacing: 0) {
                    if !model.scopes.isEmpty {
                        ScopeBar(model: model)
                        Divider()
                    }
                    cards(type).frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
    }

    @ViewBuilder
    private func cards(_ type: ResourceType) -> some View {
        if let problem = model.tableProblem, model.table.rows.isEmpty {
            ContentUnavailableView("Can't list \(type.title)", systemImage: "exclamationmark.triangle", description: Text(problem))
        } else if model.table.rows.isEmpty, model.isLoading {
            ProgressView()
        } else if model.table.rows.isEmpty {
            ContentUnavailableView("No \(type.title)", systemImage: "tray", description: Text(model.emptyReason(type)))
        } else if model.rows.isEmpty {
            ContentUnavailableView.search
        } else {
            ResourceCards(model: model, isWide: isWide, picked: picked)
                // At larger text sizes, the fields don't fit side by side.
                .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        }
    }
}
