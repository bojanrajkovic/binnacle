#if os(macOS)
import BinnacleUI
import KubeKit
import StateKit
import SwiftUI

/// The main table: one row per object, with the columns the API server prints.
public struct ResourceTableView: View {
    @Bindable var model: WindowModel
    @FocusState private var focused: Bool

    public init(model: WindowModel) {
        self.model = model
    }

    public var body: some View {
        let table = model.table
        let statusColumns = Set(["Status", "Phase", "Ready"].compactMap { table.index(ofColumn: $0) })

        Table(model.rows, selection: $model.selection, sortOrder: sortOrder, columnCustomization: columnLayout) {
            if model.showsNamespaceColumn {
                TableColumn("Namespace") { row in
                    Text(row.namespace ?? "").font(Theme.data).foregroundStyle(.secondary).lineLimit(1)
                }
                .width(min: 80, ideal: Self.namespaceWidth(in: table), max: Self.namespaceWidth(in: table) * 1.25)
                .customizationID("Namespace")
            }
            TableColumnForEach(table.columns) { column in
                let index = table.index(ofColumn: column.name) ?? 0
                // If a column's maximum is below its minimum, the table resizes the column forever and
                // the app hangs. The maximum is a multiple of the ideal width, and short values make the
                // ideal width small, so this raises the ideal width to at least the minimum.
                let minimum: CGFloat = index == 0 ? 160 : 50
                let ideal = max(Self.idealWidth(of: column, index: index, in: table), minimum)
                TableColumn(column.name, sortUsing: ColumnComparator(column: column.name)) { row in
                    cell(row, column: column, index: index, isStatus: statusColumns.contains(index), table: table)
                }
                // Every column has a maximum. Without one, the table gives each column an equal
                // share, which cuts names short while a two-digit count sits in a wide column.
                // In wide mode, the minimum is the ideal width, so ⌃W makes the table scroll sideways
                // instead of shrinking the columns until their text is cut short.
                .width(min: model.isWide ? ideal : minimum, ideal: ideal, max: ideal * (index == 0 ? 1.6 : 1.25))
                .customizationID(column.name)
                .defaultVisibility(column.defaultVisibility(wide: model.isWide))
            }
        }
        .alternatingRowBackgrounds(.disabled)
        // TableColumnForEach crashes when its column list shrinks. The list shrinks when you
        // switch from Pods to Deployments, and when the usage columns go away. A new identity for
        // each set of columns makes SwiftUI build a new table instead of removing columns.
        .id(table.columns.map(\.id))
        .focused($focused)
        .contextMenu(forSelectionType: ResourceTable.Row.ID.self) { ids in
            if let id = ids.first {
                menu(selecting: id)
            }
        } primaryAction: { _ in
            model.perform(.open)
        }
        .windowKeys(model)
        // The table that replaces the old one starts unfocused, so this focuses it if the old
        // table had focus.
        .onChange(of: table.columns.map(\.id)) { _, _ in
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

    /// The header's sort, read from and written to the model. The model owns it, so a new table
    /// starts unsorted and a table restored by leaving a scope shows its earlier sort.
    private var sortOrder: Binding<[ColumnComparator]> {
        Binding(
            get: { model.sort.map { [ColumnComparator(column: $0.column, order: $0.ascending ? .forward : .reverse)] } ?? [] },
            set: { model.sort = $0.first.map { TableSort(column: $0.column, ascending: $0.order == .forward) } })
    }

    /// Reads and writes the column layout of the type on screen, stored as JSON in
    /// `Settings.columnLayouts`. Each type has its own entry, so hiding a column on Pods changes
    /// only the Pods table.
    private var columnLayout: Binding<TableColumnCustomization<ResourceTable.Row>> {
        let typeID = model.currentType?.id ?? ""
        let settings = model.app.settings
        func saved() -> TableColumnCustomization<ResourceTable.Row> {
            settings.columnLayouts[typeID].flatMap { try? JSONDecoder().decode(TableColumnCustomization.self, from: $0) } ?? .init()
        }
        return Binding(
            get: saved,
            set: { new in
                let layout = new.forgettingDefaults(since: saved(), columns: model.table.columns, wide: model.isWide)
                settings.columnLayouts[typeID] = try? JSONEncoder().encode(layout)
            })
    }

    /// Focuses the table once it can take focus. A table that is still appearing, or is under a
    /// page that is sliding away, ignores the request, and the sidebar keeps focus.
    private func takeFocus() async {
        try? await Task.sleep(for: .milliseconds(400))
        focused = true
    }

    /// Returns a width that fits the column's longest value. A monospaced character in the body
    /// font is about 8 points wide. The Name column fits 63 characters, the longest a pod name can
    /// be. The cell truncates a longer name, such as some custom resource names, in the middle and
    /// shows the full name in a tooltip.
    private static func idealWidth(of column: ResourceTable.Column, index: Int, in table: ResourceTable) -> CGFloat {
        let longest = table.rows.lazy.map { $0.cells[safe: index]?.text.count ?? 0 }.max() ?? 0
        let characters = max(longest, column.name.count) + (index == 0 ? 3 : 0)
        return min(CGFloat(characters) * 8 + 18, index == 0 ? 546 : 260)
    }

    /// Returns a width that fits the longest namespace. The Namespace column bases its maximum
    /// width on this value, because SwiftUI's `Table` assigns all spare width to a column that has
    /// no maximum. A namespace name has at most 63 characters, so the width is at most 522 points.
    private static func namespaceWidth(in table: ResourceTable) -> CGFloat {
        let longest = table.rows.lazy.map { $0.namespace?.count ?? 0 }.max() ?? 0
        return CGFloat(max(longest, "Namespace".count)) * 8 + 18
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
                .modifier(StatusColor(nearCeiling ? .orange : nil))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .trailing)
        } else if isStatus {
            let health = Health(row: row, in: table)
            Text(text)
                .font(Theme.data)
                .modifier(StatusColor(health == .healthy ? nil : health.color))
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
            .help(text)
        } else {
            Text(text).font(Theme.data).foregroundStyle(.secondary).lineLimit(1)
        }
    }

    @ViewBuilder
    private func menu(selecting id: ResourceTable.Row.ID) -> some View {
        let actions: [WindowAction] = [.describe, .yaml, .edit, .logs, .events, .shell]
        let changes: [WindowAction] = [.portForward, .transfer, .scale, .restart, .delete]
        let row = model.table.rows.first { $0.id == id }
        if let row, model.opensTable(row) {
            Button("Show \(model.openTitle(for: row))") { run(.open, on: id) }
        }
        if let owners = row?.owners, !owners.isEmpty {
            Button(owners.count == 1 ? "Jump to \(owners[0].kind) \(owners[0].name)" : "Jump to Owner…") { run(.jumpToOwner, on: id) }
        }
        if let row, model.opensTable(row) || !row.owners.isEmpty {
            Divider()
        }
        // These actions need an object's type, which a managed release doesn't have.
        if row.flatMap(model.type(of:)) != nil {
            ForEach(actions, id: \.self) { action in
                Button(action.title) { run(action, on: id) }.disabled(!enabled(action, on: id))
            }
            Divider()
            ForEach(changes, id: \.self) { action in
                Button(action.title) { run(action, on: id) }.disabled(!enabled(action, on: id))
            }
            Divider()
        } else if let row, model.release(in: row) != nil {
            ForEach([(WindowAction.describe, DetailTab.history), (.events, .values), (.yaml, .manifest)], id: \.0) { action, tab in
                Button(tab.rawValue) { run(action, on: id) }
            }
            Divider()
        }
        Button("Copy Name") {
            if let name = model.table.rows.first(where: { $0.id == id })?.name {
                copyText(name)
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

/// Colors a cell's text, except on a selected row in a focused table. On that row, SwiftUI draws
/// the text in the selected-text color, because red or orange on the blue selection is hard to
/// read. Pass nil to leave the color unchanged.
private struct StatusColor: ViewModifier {
    let color: Color?
    @Environment(\.backgroundProminence) private var prominence

    init(_ color: Color?) {
        self.color = color
    }

    func body(content: Content) -> some View {
        if let color, prominence != .increased {
            content.foregroundStyle(color)
        } else {
            content
        }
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
#endif
