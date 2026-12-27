#if os(iOS)
import BinnacleUI
import KubeKit
import StateKit
import SwiftUI

/// Shows the current table as a list of cards, one per object, on screens that are too narrow for
/// the Mac's table.
public struct ResourceCards: View {
    let model: WindowModel
    /// Puts the status beside the name and shows more fields. Set it to true when the cards fill a
    /// wide pane.
    let isWide: Bool
    /// Runs when the user opens a card or goes to another type's cards.
    let picked: () -> Void
    @ScaledMetric(relativeTo: .caption2) private var iconWidth = 14.0

    public init(model: WindowModel, isWide: Bool, picked: @escaping () -> Void) {
        self.model = model
        self.isWide = isWide
        self.picked = picked
    }

    public var body: some View {
        let table = model.table
        let layout = CardLayout(table, limit: isWide ? 6 : 4)
        ScrollView {
            LazyVStack(spacing: 8) {
                ForEach(model.rows) { row in
                    Button { open(row) } label: { card(row, layout: layout, table: table) }
                        .buttonStyle(.plain)
                        .contextMenu { menu(row) }
                }
            }
            .padding(Theme.pagePadding)
        }
        .refreshable { await model.reload() }
    }

    /// Opens the tapped row's page, or a managed release's objects. If another row's page is already
    /// open, the new page opens on the same tab.
    private func open(_ row: ResourceTable.Row) {
        // Tapping a managed release shows its objects, as Return does on the Mac.
        guard model.release(in: row) == nil else { return model.select(row.id) { model.perform(.open) } }
        guard let type = model.type(of: row) else { return }
        model.select(row.id) {
            if model.detail == nil { model.detail = type.hasLogs ? .logs : .describe }
            picked()
        }
    }

    private func card(_ row: ResourceTable.Row, layout: CardLayout, table: ResourceTable) -> some View {
        let health = Health(row: row, in: table)
        let isOpen = model.detail != nil && model.selection == row.id
        let header = isWide ? AnyLayout(HStackLayout(spacing: Theme.pagePadding)) : AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
        return VStack(alignment: .leading, spacing: Theme.rowSpacing) {
            header {
                HStack(spacing: Theme.rowSpacing) {
                    Image(systemName: health.symbol)
                        .font(.caption2)
                        .frame(width: iconWidth)
                        .foregroundStyle(health.color)
                        .accessibilityLabel(health.label)
                    Text(row.name).font(Theme.code.weight(.semibold)).truncationMode(.middle)
                }
                // The name shrinks to leave room for the age and a short status. Some custom
                // resources put a long message in the Status column, and the card truncates that
                // message before the name.
                .layoutPriority(1)
                if isWide { Spacer(minLength: 0) }
                HStack {
                    if let status = layout.status {
                        let value = text(row, status)
                        Text(value)
                            .foregroundStyle(health == .healthy ? .secondary : health.color)
                            .fixedSize(horizontal: value.count <= 28, vertical: false)
                    }
                    if model.showsNamespaceColumn, let namespace = row.namespace { Text(namespace) }
                    if !isWide { Spacer() }
                    if let age = layout.age { Text(text(row, age)).fixedSize() }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            HStack(alignment: .top) {
                ForEach(layout.fields) { field in
                    VStack(alignment: .leading) {
                        Text(field.name).font(.caption2).foregroundStyle(.secondary)
                        // The hidden text gives the field the same width on every card.
                        ZStack(alignment: .leading) {
                            Text(field.longest).hidden()
                            Text(text(row, field.column))
                        }
                        .font(.caption.monospaced())
                        .truncationMode(.middle)
                    }
                    .fixedSize(horizontal: field.isShort, vertical: false)
                    .frame(maxWidth: field.isShort ? nil : .infinity, alignment: .leading)
                }
            }
        }
        .lineLimit(1)
        .padding(Theme.pagePadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(background(health, isOpen: isOpen), in: .rect(cornerRadius: 14))
        .contentShape(.rect(cornerRadius: 14))
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isOpen ? .isSelected : [])
    }

    private func background(_ health: Health, isOpen: Bool) -> Color {
        if isOpen { return .accentColor.opacity(0.22) }
        return health == .failing ? .red.opacity(0.1) : Color(.secondarySystemGroupedBackground)
    }

    private func text(_ row: ResourceTable.Row, _ column: Int) -> String {
        row.cells[safe: column]?.text ?? ""
    }

    @ViewBuilder
    private func menu(_ row: ResourceTable.Row) -> some View {
        if model.opensTable(row) {
            Button("Show \(model.openTitle(for: row))", systemImage: "square.stack") {
                model.select(row.id) {
                    model.perform(.open)
                    picked()
                }
            }
        }
        if model.release(in: row) != nil {
            Button("Show History", systemImage: "clock") {
                model.select(row.id) {
                    model.detail = .history
                    picked()
                }
            }
        }
        ForEach(row.owners, id: \.self) { owner in
            Button("Jump to \(owner.kind) \(owner.name)", systemImage: "arrow.up") {
                model.select(row.id) {
                    Task { await model.jump(to: owner) }
                    picked()
                }
            }
        }
        Button("Copy Name", systemImage: "doc.on.doc") { copyText(row.name) }
        if let type = model.type(of: row) {
            Divider()
            ChangeButtons(type: type) { model.requestChange($0, to: row) }
        }
    }
}

/// Buttons for the changes that a type allows. The buttons also appear in a read-only
/// context, where `WindowModel` shows a notice instead of making the change.
public struct ChangeButtons: View {
    let type: ResourceType
    let perform: (WindowAction) -> Void

    public init(type: ResourceType, perform: @escaping (WindowAction) -> Void) {
        self.type = type
        self.perform = perform
    }

    public var body: some View {
        if type.canRestart { button(.restart, "arrow.clockwise") }
        if type.scalable { button(.scale, "slider.horizontal.3") }
        if type.canDelete { button(.delete, "trash", role: .destructive) }
    }

    private func button(_ action: WindowAction, _ symbol: String, role: ButtonRole? = nil) -> some View {
        Button(action.title, systemImage: symbol, role: role) { perform(action) }
    }
}
#endif
