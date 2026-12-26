import BinnacleUI
import EditUI
import ResourcesUI
import StateKit
import SwiftUI

/// The page for one object, with Describe, YAML, Events, Logs, and Shell tabs.
struct ObjectPage: View {
    let model: WindowModel

    var body: some View {
        Group {
            if model.shownRef != nil, let tab = model.detail {
                VStack(spacing: 0) {
                    Picker("View", selection: Binding(get: { tab }, set: { model.detail = $0 })) {
                        ForEach(DetailTab.allCases) { tab in Text(tab.rawValue).tag(tab) }
                    }
                    .pickerStyle(.segmented)
                    .padding(Theme.pagePadding)
                    if tab == .yaml, let edit = model.edit {
                        EditProblem(model: model, edit: edit)
                            .padding([.horizontal, .bottom], Theme.pagePadding)
                    }
                    ZStack {
                        DetailTabContent(model: model, tab: tab)
                            .opacity(showsEditor ? 0 : 1)
                            .allowsHitTesting(!showsEditor)
                            .accessibilityHidden(showsEditor)
                        // The editor stays in the stack while another tab is open, so it keeps its undo
                        // history and scroll position.
                        if let edit = model.edit {
                            YAMLEditor(edit: edit, isVisible: showsEditor)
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
        .navigationTitle(model.shownRef?.name ?? "")
        .navigationBarTitleDisplayMode(.inline)
        // The back button would close the editor before the user chooses whether to discard the draft.
        .navigationBarBackButtonHidden(model.edit != nil)
        .toolbar {
            if let edit = model.edit {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { model.cancelEdit() }.disabled(!edit.isEditing)
                }
                if showsEditor {
                    ToolbarItem(placement: .confirmationAction) {
                        if case .checking = edit.phase {
                            ProgressView().accessibilityLabel("Checking the changes")
                        } else {
                            Button("Apply…") { Task { await edit.check() } }
                                .keyboardShortcut(.return, modifiers: .command)
                                .disabled(!edit.isEditing)
                        }
                    }
                }
            }
            if model.edit == nil, model.selectedChildKind != nil {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Show \(model.openTitle(for: model.selectedRow))", systemImage: "square.stack") { model.perform(.open) }
                }
            }
            if model.edit == nil, let type = model.currentType, model.selectedRow != nil {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu("Actions", systemImage: "ellipsis") {
                        if type.canUpdate { Button("Edit YAML", systemImage: "square.and.pencil") { model.perform(.edit) } }
                        ChangeButtons(type: type) { model.perform($0) }
                    }
                }
            }
        }
    }

    private var showsEditor: Bool { model.edit != nil && model.detail == .yaml }
}
