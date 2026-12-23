import BinnacleUI
import KubeKit
import ResourcesUI
import StateKit
import SwiftUI

/// The page that slides in over the table: the selected object's description, YAML, events, logs,
/// and a shell, each at the window's full width.
struct DetailPage: View {
    @Bindable var model: WindowModel
    @FocusState private var focused: Bool

    var body: some View {
        Group {
            if let ref = model.selectedRef, let row = model.selectedRow, let tab = model.detail {
                VStack(spacing: 0) {
                    header(ref, row)
                    Divider()
                    DetailTabContent(model: model, tab: tab)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else {
                ContentUnavailableView("Nothing selected", systemImage: "list.bullet.rectangle", description: Text("The filter hides the object."))
            }
        }
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .windowKeys(model)
        .onAppear { focused = true }
        .onChange(of: model.focusRequest) { _, request in
            if request == .detail {
                focused = true
                model.focusRequest = nil
            }
        }
    }

    private func header(_ ref: ObjectRef, _ row: ResourceTable.Row) -> some View {
        let health = Health(row: row, in: model.table)
        let status = ["Status", "Phase"].lazy.compactMap { model.table.index(ofColumn: $0) }.first.flatMap { row.cells[safe: $0]?.text }
        return HStack(alignment: .center, spacing: Theme.pagePadding) {
            VStack(alignment: .leading, spacing: 4) {
                Text(ref.name)
                    .font(Theme.data.weight(.semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                HStack(spacing: Theme.rowSpacing) {
                    if let status, !status.isEmpty {
                        // Some custom resources put a long message in the Status column. The kind
                        // and namespace have a higher layout priority, so the status truncates
                        // first. The Describe tab shows the whole message.
                        Label(status, systemImage: health.symbol)
                            .foregroundStyle(health.color)
                            .help(status)
                    }
                    Text([ref.type.kind, ref.namespace].compactMap(\.self).joined(separator: " · "))
                        .foregroundStyle(.secondary)
                        .layoutPriority(1)
                }
                .font(.callout)
                .lineLimit(1)
            }
            Spacer()
            Picker("View", selection: Binding(get: { model.detail ?? .describe }, set: { model.detail = $0 })) {
                ForEach(DetailTab.allCases) { tab in
                    Text(tab.rawValue).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
        }
        .padding(Theme.pagePadding)
    }
}
