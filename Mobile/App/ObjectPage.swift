import BinnacleUI
import ResourcesUI
import StateKit
import SwiftUI

/// The page for one object, with Describe, YAML, Events, Logs, and Shell tabs.
struct ObjectPage: View {
    let model: WindowModel

    var body: some View {
        Group {
            if model.selectedRow != nil, let tab = model.detail {
                VStack(spacing: 0) {
                    Picker("View", selection: Binding(get: { tab }, set: { model.detail = $0 })) {
                        ForEach(DetailTab.allCases) { tab in Text(tab.rawValue).tag(tab) }
                    }
                    .pickerStyle(.segmented)
                    .padding(Theme.pagePadding)
                    DetailTabContent(model: model, tab: tab)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else {
                ContentUnavailableView("Nothing selected", systemImage: "list.bullet.rectangle", description: Text("The filter hides the object."))
            }
        }
        .navigationTitle(model.selectedRow?.name ?? "")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if model.selectedChildKind != nil {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Show \(model.openTitle(for: model.selectedRow))", systemImage: "square.stack") { model.perform(.open) }
                }
            }
            if let type = model.currentType, model.selectedRow != nil {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu("Actions", systemImage: "ellipsis") {
                        ChangeButtons(type: type) { model.perform($0) }
                    }
                }
            }
        }
    }
}
