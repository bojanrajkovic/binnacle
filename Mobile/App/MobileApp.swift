import StateKit
import SwiftUI

@main
struct MobileApp: App {
    @State private var model = WindowModel(app: AppModel(source: .demo))

    var body: some Scene {
        WindowGroup { MainView(model: model) }
    }
}
