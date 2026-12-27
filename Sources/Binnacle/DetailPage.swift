import BinnacleUI
import EditUI
import KubeKit
import ResourcesUI
import StateKit
import SwiftUI

/// The page that slides in over the table. It shows the selected object's description, YAML, events,
/// logs, and shell, or the selected release's history, values, manifest, and notes.
struct DetailPage: View {
    @Bindable var model: WindowModel
    @FocusState private var focused: Bool

    var body: some View {
        Group {
            if let ref = model.pageRef, let tab = model.detail {
                VStack(spacing: 0) {
                    header(ref, model.selectedRow)
                    Divider()
                    if tab == .yaml {
                        EditBar(model: model)
                        Divider()
                    }
                    ZStack {
                        DetailTabContent(model: model, tab: tab)
                            .opacity(showsEditor ? 0 : 1)
                            .allowsHitTesting(!showsEditor)
                            .accessibilityHidden(showsEditor)
                        // The editor stays in the stack while another tab is open, so it keeps its undo
                        // history and scroll position.
                        if let edit = model.edit {
                            YAMLEditor(model: model, edit: edit, isVisible: showsEditor)
                                .id(ObjectIdentifier(edit))
                                .opacity(showsEditor ? 1 : 0)
                                .allowsHitTesting(showsEditor)
                                .accessibilityHidden(!showsEditor)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .reviewsEdit(model)
            } else {
                ContentUnavailableView("Nothing selected", systemImage: "list.bullet.rectangle", description: Text("The filter hides the object."))
            }
        }
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .windowKeys(model)
        // Popping the page would remove the editor before the user answers whether to discard the
        // draft. The Cancel button and ⌘[ ask first.
        .navigationBarBackButtonHidden(model.edit != nil)
        .onAppear { focused = true }
        // The hidden editor would otherwise keep the focus, and the page's keys wouldn't work.
        .onChange(of: showsEditor) { _, shows in
            if !shows { focused = true }
        }
        .onChange(of: model.focusRequest) { _, request in
            // `YAMLEditor` takes the focus itself.
            if request == .detail, !showsEditor {
                focused = true
                model.focusRequest = nil
            }
        }
    }

    /// Whether the editor covers the tab's content.
    private var showsEditor: Bool { model.edit != nil && model.detail == .yaml }

    private func header(_ ref: ObjectRef, _ row: ResourceTable.Row?) -> some View {
        let health = row.map { Health(row: $0, in: model.table) } ?? .unknown
        let status = ["Status", "Phase"].lazy.compactMap { model.table.index(ofColumn: $0) }.first.flatMap { row?.cells[safe: $0]?.text }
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
                    Text([model.selectedRelease.map { "\($0.manager.rawValue) release" } ?? ref.type.kind, ref.namespace].compactMap(\.self).joined(separator: " · "))
                        .foregroundStyle(.secondary)
                        .layoutPriority(1)
                }
                .font(.callout)
                .lineLimit(1)
            }
            Spacer()
            Picker("View", selection: Binding(get: { model.detail ?? .describe }, set: { model.detail = $0 })) {
                ForEach(model.detailTabs) { tab in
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
