import LogsUI
import StateKit
import SwiftUI

/// The pane under the table: logs of the selected row, or why there are none.
struct LogsPane: View {
    let model: WindowModel

    var body: some View {
        if let ref = model.selectedRef {
            if ref.type.hasLogs {
                LogView(model: model.logs)
            } else {
                ContentUnavailableView("\(ref.type.title) have no logs", systemImage: "text.alignleft")
            }
        } else {
            ContentUnavailableView(
                "Nothing selected", systemImage: "text.alignleft",
                description: Text("Select a pod, workload, or service to read its logs."))
        }
    }
}
