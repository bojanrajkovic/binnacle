import KubeKit
import StateKit
import SwiftUI

/// Lists the resource types that the cluster serves. Pinned types come first, then the types in
/// each API group.
struct TypeList: View {
    let model: WindowModel
    /// Runs when the user picks a type. The parent view uses it to show that type's cards.
    let picked: () -> Void
    /// Opens the list of contexts.
    let manageContexts: () -> Void

    var body: some View {
        List {
            Section("Pinned") {
                ForEach(model.pinnedTypes) { row($0) }
                row(.managedRelease, canPin: false)
            }
            ForEach(model.groups) { group in
                Section(group.name) { ForEach(group.types) { row($0) } }
            }
        }
        .overlay {
            if model.types.isEmpty, case .connecting = model.connection { ProgressView() }
        }
        .navigationTitle(model.context?.name ?? "Binnacle")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarTitleMenu {
            Picker("Context", selection: Binding(get: { model.context }, set: { context in
                if let context { Task { await model.connect(to: context) } }
            })) {
                ForEach(model.app.contexts) { context in Text(context.name).tag(ContextInfo?.some(context)) }
            }
            Divider()
            Button("Manage Contexts…", systemImage: "key.horizontal", action: manageContexts)
        }
    }

    private func row(_ type: ResourceType, canPin: Bool = true) -> some View {
        let isCurrent = model.sidebarDestination == .resource(type)
        let isPinned = model.app.settings.pinnedTypes.contains(type.id)
        return Button {
            picked()
            Task { await model.show(.resource(type)) }
        } label: {
            HStack {
                Label(type.title, systemImage: type.symbol).lineLimit(1)
                Spacer()
                if let count = model.counts[type.id], count.rows > 0 {
                    Text(count.rows, format: .number).foregroundStyle(count.needsAttention ? .orange : .secondary)
                }
            }
            .contentShape(.rect)
        }
        .foregroundStyle(.primary)
        .listRowBackground(isCurrent ? Color.accentColor.opacity(0.18) : nil)
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
        .swipeActions {
            if canPin {
                Button(isPinned ? "Unpin" : "Pin", systemImage: isPinned ? "pin.slash" : "pin") {
                    Task { await model.togglePin(type) }
                }
                .tint(.accentColor)
            }
        }
    }
}
