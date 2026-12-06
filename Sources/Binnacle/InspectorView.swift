import BinnacleUI
import KubeKit
import LogsUI
import ResourcesUI
import StateKit
import SwiftUI

/// The trailing pane: the selected object's description, YAML, logs, and events.
struct InspectorView: View {
    @Bindable var model: WindowModel

    var body: some View {
        if let ref = model.selectedRef, let row = model.selectedRow {
            VStack(spacing: 0) {
                header(ref, row)
                Picker("View", selection: $model.inspectorTab) {
                    ForEach(InspectorTab.allCases) { tab in Text(tab.rawValue).tag(tab) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .padding([.horizontal, .bottom], Theme.pagePadding)
                Divider()
                tab
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        } else {
            ContentUnavailableView("Nothing selected", systemImage: "sidebar.trailing", description: Text("Select a row to see its details."))
        }
    }

    private func header(_ ref: ObjectRef, _ row: ResourceTable.Row) -> some View {
        let health = Health(row: row, in: model.table)
        let status = ["Status", "Phase"].lazy.compactMap { model.table.index(ofColumn: $0) }.first.flatMap { row.cells[safe: $0]?.text }
        return VStack(alignment: .leading, spacing: 4) {
            Text(ref.name)
                .font(Theme.data.weight(.semibold))
                .lineLimit(2)
                .truncationMode(.middle)
                .textSelection(.enabled)
            HStack(spacing: Theme.rowSpacing) {
                if let status, !status.isEmpty {
                    Label(status, systemImage: health.symbol)
                        .foregroundStyle(health.color)
                }
                Text([ref.type.kind, ref.namespace].compactMap(\.self).joined(separator: " · "))
                    .foregroundStyle(.secondary)
            }
            .font(.callout)
            .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(Theme.pagePadding)
    }

    @ViewBuilder
    private var tab: some View {
        if let problem = model.inspectorProblem {
            ContentUnavailableView("Can't show this", systemImage: "exclamationmark.triangle", description: Text(problem))
        } else {
            switch model.inspectorTab {
            case .describe:
                if let description = model.description { DescribeView(description: description) } else { ProgressView() }
            case .yaml:
                if let yaml = model.yaml { CodeText(yaml) } else { ProgressView() }
            case .events:
                if let events = model.events { EventsView(events: events) } else { ProgressView() }
            case .logs:
                LogView(model: model.logs)
            }
        }
    }
}
