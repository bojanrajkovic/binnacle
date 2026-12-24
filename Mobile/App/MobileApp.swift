import Foundation
import KubeKit
import StateKit
import SwiftUI

@main
struct MobileApp: App {
    /// Nil with `BINNACLE_DEMO=1`, which shows invented data and contacts no cluster.
    private let store: ContextStore?
    @State private var model: WindowModel

    init() {
        let store = ProcessInfo.processInfo.environment["BINNACLE_DEMO"] == "1" ? nil : ContextStore()
        self.store = store
        let source = store.map { store in ContextSource.kubeconfigs { try store.contexts().map(Kubeconfig.init) } }
        _model = State(initialValue: WindowModel(app: AppModel(source: source ?? .demo)))
    }

    var body: some Scene {
        WindowGroup { MainView(model: model, store: store) }
    }
}
