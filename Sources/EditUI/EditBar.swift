import BinnacleUI
import KubeKit
import StateKit
import SwiftUI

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
                if let problem = edit.problem ?? missing(edit) {
                    Label(problem, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                        .font(.callout)
                        .textSelection(.enabled)
                }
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

    private func missing(_ edit: EditModel) -> String? {
        model.editedRowIsMissing ? "\(edit.target.title) is no longer in the table." : nil
    }
}
