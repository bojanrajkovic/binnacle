import BinnacleUI
import KubeKit
import StateKit
import SwiftUI

extension View {
    /// Asks the user to confirm each change that the model wants to make.
    func confirmsChanges(_ model: WindowModel) -> some View {
        alert(
            model.pendingAction.map { "\($0.verb) \($0.ref.title)?" } ?? "",
            isPresented: Binding(get: { model.pendingAction != nil }, set: { if !$0 { model.pendingAction = nil } }),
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
        #if os(macOS)
        form
            .frame(width: 360)
            .fixedSize(horizontal: false, vertical: true)
        #else
        NavigationStack { form }.presentationDetents([.height(240)])
        #endif
    }

    private var form: some View {
        Form {
            Section("Scale \(target.title)") {
                Stepper(value: $replicas, in: 0...500) {
                    LabeledContent("Replicas") { Text("\(replicas)").font(Theme.data) }
                }
            }
        }
        .formStyle(.grouped)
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
