import BinnacleUI
import KubeKit
import StateKit
import SwiftUI

extension View {
    /// Shows the diff of an edit after the server accepts the draft, and saves the draft when the user
    /// confirms.
    public func reviewsEdit(_ model: WindowModel) -> some View {
        sheet(isPresented: Binding(get: { model.edit?.review != nil }, set: { if !$0 { model.edit?.cancelReview() } })) {
            if let edit = model.edit { ReviewSheet(edit: edit) { await model.applyEdit() } }
        }
    }
}

/// The sheet that asks the user to confirm an edit. It shows the changed lines and the object's
/// namespace and context.
public struct ReviewSheet: View {
    let edit: EditModel
    let apply: () async -> Void

    public init(edit: EditModel, apply: @escaping () async -> Void) {
        self.edit = edit
        self.apply = apply
    }

    private var isApplying: Bool {
        if case .applying = edit.phase { true } else { false }
    }

    public var body: some View {
        #if os(macOS)
        content
            .frame(minWidth: 520, idealWidth: 720, maxWidth: .infinity, minHeight: 320, idealHeight: 520, maxHeight: .infinity)
        #else
        NavigationStack { content }
            .interactiveDismissDisabled(isApplying)
        #endif
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: Theme.pagePadding) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Apply changes to \(edit.target.title)?").font(.headline)
                Text([edit.target.namespace.map { "Namespace \($0)" }, "Context \(edit.context)"].compactMap(\.self).joined(separator: " · "))
                    .foregroundStyle(.secondary)
            }
            if edit.review?.objectChanged == true {
                Label(
                    "This object changed while you were editing. Lines marked − may be someone else's changes. Applying your draft would undo them.",
                    systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            DiffView(diff: edit.review?.diff)
        }
        .padding(20)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") { edit.cancelReview() }.disabled(isApplying)
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Apply") { Task { await apply() } }.disabled(isApplying)
            }
        }
    }
}
