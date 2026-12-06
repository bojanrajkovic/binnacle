import SwiftUI

@main
struct BinnacleApp: App {
    var body: some Scene {
        WindowGroup {
            ContentUnavailableView("No cluster", systemImage: "helm", description: Text("Binnacle hasn't connected to a cluster yet."))
                .frame(minWidth: 720, minHeight: 480)
        }
    }
}
