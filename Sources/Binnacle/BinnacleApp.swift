import AppKit
import KubeKit
import StateKit
import SwiftUI

@main
enum Main {
    static func main() {
        let environment = ProcessInfo.processInfo.environment
        // A developer tool: renders the app's screens to PNG files and exits.
        if let directory = environment["BINNACLE_SNAPSHOT_DIR"] {
            Snapshots.run(into: URL(fileURLWithPath: directory, isDirectory: true), demo: environment["BINNACLE_DEMO"] == "1")
        } else {
            BinnacleApp.main()
        }
    }
}

/// Owns the state every window shares, and stops the port-forwards when the app quits.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    /// `BINNACLE_DEMO=1` shows invented data and contacts no cluster.
    let app = ProcessInfo.processInfo.environment["BINNACLE_DEMO"] == "1"
        ? AppModel(source: .demo) : AppModel(source: .kubeconfigs { [try Kubeconfig.load()] }, syncStore: SyncedContextStore())

    /// Stops the port-forwards and closes the connections before the app quits.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        Task {
            await app.shutdown()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}

struct BinnacleApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate

    var body: some Scene {
        WindowGroup {
            WindowRoot(app: delegate.app)
        }
        .defaultSize(width: 1280, height: 800)
        .commands { AppCommands() }

        SwiftUI.Settings {
            SettingsView(app: delegate.app)
        }
    }
}

/// One window: its own model and connection, so windows can show different clusters.
struct WindowRoot: View {
    let app: AppModel
    @State private var model: WindowModel

    init(app: AppModel) {
        self.app = app
        _model = State(initialValue: WindowModel(app: app))
    }

    var body: some View {
        MainView(model: model)
            .focusedSceneValue(\.windowModel, model)
            .dismissalConfirmationDialog(
                "Discard your changes to \(model.edit?.target.title ?? "")?", shouldPresent: model.edit?.hasChanges == true
            ) {
                Button("Discard Changes", role: .destructive) {}
                Button("Keep Editing", role: .cancel) {}
            } message: {
                Text("You haven't applied them.")
            }
            .task {
                if model.context == nil, let context = app.initialContext {
                    await model.connect(to: context)
                }
            }
            .onDisappear {
                Task { await model.disconnect() }
            }
    }
}

extension FocusedValues {
    /// The model of the window the menu bar acts on.
    @Entry var windowModel: WindowModel?
}
