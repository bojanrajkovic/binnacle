import BinnacleUI
import KubeKit
import StateKit
import SwiftUI

/// The main table: one row per object, with the columns the API server prints.
public struct ResourceTableView: View {
    @Bindable var model: WindowModel
    @State private var sortOrder: [ColumnComparator] = []
    @FocusState private var focused: Bool

    public init(model: WindowModel) {
        self.model = model
    }

    public var body: some View {
        let table = model.table
        let statusColumns = Set(["Status", "Phase", "Ready"].compactMap { table.index(ofColumn: $0) })

        Table(model.rows, selection: $model.selection, sortOrder: $sortOrder) {
            if model.showsNamespaceColumn {
                TableColumn("Namespace") { row in
                    Text(row.namespace ?? "").font(Theme.data).foregroundStyle(.secondary).lineLimit(1)
                }
                .width(min: 80, ideal: 120)
            }
            TableColumnForEach(model.columns) { column in
                let index = table.index(ofColumn: column.name) ?? 0
                TableColumn(column.name, sortUsing: ColumnComparator(column: column.name)) { row in
                    cell(row, column: column, index: index, isStatus: statusColumns.contains(index), table: table)
                }
                // Every column has a maximum. Without one, the table gives each column an equal
                // share, which cuts names short while a two-digit count sits in a wide column.
                .width(
                    min: index == 0 ? 160 : 50, ideal: Self.idealWidth(of: column, index: index, in: table),
                    max: Self.idealWidth(of: column, index: index, in: table) * (index == 0 ? 1.6 : 1.25))
            }
        }
        // TableColumnForEach crashes when its column list shrinks. The list shrinks when you
        // switch from Pods to Deployments, and when the usage columns go away. A new identity for
        // each set of columns makes SwiftUI build a new table instead of removing columns.
        .id(model.columns.map(\.id))
        .focused($focused)
        .contextMenu(forSelectionType: ResourceTable.Row.ID.self) { ids in
            if let id = ids.first {
                menu(selecting: id)
            }
        } primaryAction: { _ in
            model.perform(.describe)
        }
        .windowKeys(model)
        .onChange(of: sortOrder) { _, order in
            model.sort = order.first.map { TableSort(column: $0.column, ascending: $0.order == .forward) }
        }
        .onChange(of: model.destination) { _, _ in sortOrder = [] }
        // The table that replaces the old one starts unfocused, so this focuses it if the old
        // table had focus.
        .onChange(of: model.columns.map(\.id)) { _, _ in
            if focused { Task { await takeFocus() } }
        }
        .onChange(of: model.focusRequest) { _, request in
            if request == .table {
                model.focusRequest = nil
                Task { await takeFocus() }
            }
        }
        .task { await takeFocus() }
    }

    /// Focuses the table once it can take focus. A table that is still appearing, or is under a
    /// page that is sliding away, ignores the request, and the sidebar keeps focus.
    private func takeFocus() async {
        try? await Task.sleep(for: .milliseconds(400))
        focused = true
    }

    /// A width that fits the column's longest value. A monospaced character in the body font is about 8 points wide.
    private static func idealWidth(of column: ResourceTable.Column, index: Int, in table: ResourceTable) -> CGFloat {
        let longest = table.rows.lazy.map { $0.cells[safe: index]?.text.count ?? 0 }.max() ?? 0
        let characters = max(longest, column.name.count) + (index == 0 ? 3 : 0)
        return min(CGFloat(characters) * 8 + 18, index == 0 ? 420 : 260)
    }

    /// Usage columns that show a percentage of a ceiling: a pod's limit, or a node's allocatable
    /// resources.
    private static let ceilingColumns: Set<String> = ["%CPU/L", "%MEM/L", "%CPU", "%MEM"]

    @ViewBuilder
    private func cell(_ row: ResourceTable.Row, column: ResourceTable.Column, index: Int, isStatus: Bool, table: ResourceTable) -> some View {
        let text = row.cells[safe: index]?.text ?? ""
        if case .measured(let value, _)? = row.cells[safe: index] {
            // Usage cells are right-aligned so the digits line up. A percentage of a ceiling
            // turns orange at 90% or more.
            let nearCeiling = Self.ceilingColumns.contains(column.name) && value >= 90
            Text(text)
                .font(Theme.data)
                .foregroundStyle(nearCeiling ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .trailing)
        } else if isStatus {
            let health = Health(row: row, in: table)
            Text(text)
                .font(Theme.data)
                .foregroundStyle(health == .healthy ? AnyShapeStyle(.primary) : AnyShapeStyle(health.color))
                .lineLimit(1)
        } else if index == 0 {
            let health = Health(row: row, in: table)
            HStack(spacing: Theme.rowSpacing) {
                Image(systemName: health.symbol)
                    .font(.caption2)
                    .foregroundStyle(health.color)
                    .accessibilityLabel(health.label)
                Text(text).font(Theme.data).lineLimit(1).truncationMode(.middle)
            }
        } else {
            Text(text).font(Theme.data).foregroundStyle(.secondary).lineLimit(1)
        }
    }

    @ViewBuilder
    private func menu(selecting id: ResourceTable.Row.ID) -> some View {
        let actions: [WindowAction] = [.describe, .yaml, .logs, .events]
        let changes: [WindowAction] = [.portForward, .scale, .restart, .delete]
        ForEach(actions, id: \.self) { action in
            Button(action.title) { run(action, on: id) }.disabled(!enabled(action, on: id))
        }
        Divider()
        ForEach(changes, id: \.self) { action in
            Button(action.title) { run(action, on: id) }.disabled(!enabled(action, on: id))
        }
        Divider()
        Button("Copy Name") {
            if let name = model.table.rows.first(where: { $0.id == id })?.name {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(name, forType: .string)
            }
        }
    }

    /// A context menu acts on the row under the pointer, which becomes the selection.
    private func run(_ action: WindowAction, on id: ResourceTable.Row.ID) {
        model.selection = id
        model.perform(action)
    }

    private func enabled(_ action: WindowAction, on id: ResourceTable.Row.ID) -> Bool {
        id == model.selection ? model.isEnabled(action) : true
    }
}

/// Identifies the sorted column to SwiftUI's table header. `compare` always returns equal, because
/// `ResourceTable.sortedRows(by:)` does the sorting: Age by creation time, and numbers as numbers.
struct ColumnComparator: SortComparator, Hashable {
    let column: String
    var order: SortOrder = .forward

    func compare(_ left: ResourceTable.Row, _ right: ResourceTable.Row) -> ComparisonResult {
        .orderedSame
    }
}
