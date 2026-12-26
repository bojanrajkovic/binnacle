import BinnacleUI
import KubeKit
import StateKit
import SwiftUI

#if os(macOS)
/// The strip above the YAML. It has the Edit button. During an edit, it shows the last problem and
/// the Cancel and Apply buttons instead.
public struct EditBar: View {
    let model: WindowModel

    public init(model: WindowModel) {
        self.model = model
    }

    public var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Theme.pagePadding) {
            if let edit = model.edit {
                EditProblem(model: model, edit: edit)
                Spacer(minLength: 0)
                if case .checking = edit.phase {
                    ProgressView().controlSize(.small).accessibilityLabel("Checking the changes")
                }
                Button("Cancel") { model.cancelEdit() }
                    .disabled(!edit.isEditing)
                Button("Apply…") { Task { await edit.check() } }
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(!edit.isEditing)
            } else {
                Spacer(minLength: 0)
                let refusal = model.selectedRef.flatMap(model.editRefusal)
                Button("Edit") { model.perform(.edit) }
                    .disabled(model.selectedRef == nil || refusal != nil)
                    .help(refusal ?? "Edit this object's YAML")
            }
        }
        .padding(.horizontal, Theme.pagePadding)
        .padding(.vertical, 6)
    }
}
#endif

/// Shows why the last check or save failed, or warns that the object is no longer in the table. If
/// neither applies, the view is empty.
public struct EditProblem: View {
    let model: WindowModel
    let edit: EditModel

    public init(model: WindowModel, edit: EditModel) {
        self.model = model
        self.edit = edit
    }

    public var body: some View {
        if let problem = edit.problem ?? (model.editedRowIsMissing ? "\(edit.target.title) is no longer in the table." : nil) {
            let label = Label(problem, systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.red)
                .font(.callout)
                .textSelection(.enabled)
            #if os(macOS)
            label
            #else
            // The height limit leaves room for the editor above the keyboard. A longer message scrolls.
            ScrollView { label.frame(maxWidth: .infinity, alignment: .leading) }
                .frame(maxHeight: 120)
                .fixedSize(horizontal: false, vertical: true)
            #endif
        }
    }
}
