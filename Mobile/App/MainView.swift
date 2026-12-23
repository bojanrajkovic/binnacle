import KubeKit
import StateKit
import SwiftUI

/// Shows the app's three pages: the resource types, a type's cards, and an object.
///
/// A narrow screen, such as a closed iPhone Duo or any other iPhone, shows one page at a time. A
/// wide screen also shows the previous page on the left, so types are beside cards, and cards are
/// beside an open object. This view leaves the column widths to SwiftUI, which moves the edge
/// between the columns to the fold when an iPhone Duo is half open.
struct MainView: View {
    @Bindable var model: WindowModel
    @Environment(\.horizontalSizeClass) private var width
    @State private var column = NavigationSplitViewColumn.detail
    @State private var columns = NavigationSplitViewVisibility.automatic
    @State private var isPortrait = false

    var body: some View {
        // The app uses the same split view at every width, so an open shell keeps running when the
        // device folds.
        NavigationSplitView(columnVisibility: $columns, preferredCompactColumn: $column) {
            if width == .regular, model.detail != nil {
                CardsPage(model: model, isWide: false, picked: closeDrawer)
            } else {
                TypeList(model: model) {
                    column = .detail
                    closeDrawer()
                }
            }
        } detail: {
            NavigationStack {
                CardsPage(model: model, isWide: width == .regular)
                    .navigationDestination(isPresented: Binding(
                        get: { model.detail != nil },
                        set: { if !$0, model.detail != nil { model.perform(.back) } })
                    ) {
                        ObjectPage(model: model)
                    }
            }
        }
        .navigationSplitViewStyle(.balanced)
        .confirmsChanges(model)
        .sheet(item: $model.sheet) { sheet in
            if case .scale(let ref, let current) = sheet {
                ScaleSheet(target: ref, current: current) { replicas in model.request(.scale(ref, replicas: replicas)) }
            }
        }
        .overlay(alignment: .bottom) { NoticeBanner(model: model) }
        // The keyboard shrinks `screen.size` and grows the bottom inset. Adding the insets keeps an
        // open keyboard from looking like a rotation to landscape.
        .onGeometryChange(for: Bool.self) { screen in
            let insets = screen.safeAreaInsets
            return screen.size.height + insets.top + insets.bottom > screen.size.width + insets.leading + insets.trailing
        } action: { portrait in
            isPortrait = portrait
            columns = portrait ? .detailOnly : .all
        }
        .task {
            guard model.connection == .idle, let context = model.app.initialContext else { return }
            await model.connect(to: context)
            openRequestedScreen()
        }
    }

    /// Closes the left column when it's a drawer. A wide screen in portrait shows that column as a
    /// drawer over the current page, and SwiftUI leaves the drawer open after a tap. In landscape,
    /// both columns fit, so the left column stays open.
    private func closeDrawer() {
        if isPortrait { columns = .detailOnly }
    }

    /// Opens the page that the `BINNACLE_SCREEN` environment variable names, so a script can take a
    /// screenshot of it. The value is `types` or a `DetailTab` name.
    private func openRequestedScreen() {
        let screen = ProcessInfo.processInfo.environment["BINNACLE_SCREEN"]
        if screen == "types" { column = .sidebar }
        if let tab = screen.flatMap(DetailTab.init) { model.detail = tab }
    }
}
