import AppKit
import ForwardsUI
import KubeKit
import StateKit
import SwiftUI

/// Renders the app's screens to PNG files, so you can check layout without opening the app.
///
/// Run the built executable with `BINNACLE_SNAPSHOT_DIR=<directory>`. With `BINNACLE_DEMO=1` the
/// screens show invented data, which is what docs use. Without it they show the kubeconfig's
/// current context, and only read from it. `BINNACLE_SNAPSHOT_SCENES` takes comma-separated scene
/// name prefixes. Uses its own settings, not the app's.
@MainActor
enum Snapshots {
    static func run(into directory: URL, demo: Bool) {
        let application = NSApplication.shared
        application.setActivationPolicy(.accessory)
        Task {
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                try await render(into: directory, demo: demo)
            } catch {
                print("snapshot failed: \(error)")
            }
            exit(0)
        }
        application.run()
    }

    private static let size = NSSize(width: 1360, height: 860)

    private static func render(into directory: URL, demo: Bool) async throws {
        let wanted = ProcessInfo.processInfo.environment["BINNACLE_SNAPSHOT_SCENES"]?.split(separator: ",").map(String.init)

        func scene(_ name: String, size: NSSize = size, settle: Duration = .seconds(2), _ view: some View) async throws {
            guard wanted?.contains(where: name.hasPrefix) ?? true else { return }
            for dark in [false, true] {
                let url = directory.appending(path: "\(name)-\(dark ? "dark" : "light").png")
                try await snapshot(view, size: size, dark: dark, settle: settle, to: url)
                print("wrote \(url.path)")
            }
        }

        guard let defaults = UserDefaults(suiteName: "binnacle-snapshots") else { return }
        defaults.removePersistentDomain(forName: "binnacle-snapshots")
        let app = AppModel(settings: StateKit.Settings(defaults: defaults), demo: demo)
        let model = WindowModel(app: app)
        guard let context = app.initialContext else {
            print("no context: \(app.kubeconfigProblem ?? "the kubeconfig is empty")")
            return
        }
        await model.connect(to: context)
        guard case .connected = model.connection else {
            try await scene("connect-problem", MainView(model: model))
            return
        }

        // Pods: the first row that isn't healthy, else the first row.
        await model.run(command: "pods")
        let table = model.table
        let troubled = model.rows.first { [.failing, .pending].contains(Health(row: $0, in: table)) }
        model.selection = (demo ? model.rows.first { $0.name == DemoCluster.failingPod } : troubled)?.id ?? model.rows.first?.id

        for tab in InspectorTab.allCases {
            model.inspectorTab = tab
            await model.refreshInspector()
            try await scene("pods-\(tab.rawValue.lowercased())", MainView(model: model))
        }

        model.inspectorTab = .describe
        await model.refreshInspector()
        model.showsLogs = true
        await model.refreshLogs()
        try await scene("pods-logs", settle: .seconds(4), MainView(model: model))
        model.showsLogs = false

        model.filterText = demo ? "relay" : ""
        model.sort = TableSort(column: "Age")
        try await scene("pods-filtered", MainView(model: model))
        model.filterText = ""
        model.sort = nil

        for name in ["deployments", "services", "nodes"] {
            await model.run(command: name)
            await model.refreshInspector()
            try await scene(name, MainView(model: model))
        }

        // A custom resource type, to show that CRDs get real columns.
        if let custom = model.types.first(where: { $0.group.contains(".") && !$0.group.hasSuffix(".k8s.io") && $0.kind == "Certificate" })
            ?? model.types.first(where: { $0.group.contains(".") && !$0.group.hasSuffix(".k8s.io") }) {
            await model.show(.resource(custom))
            await model.refreshInspector()
            try await scene("custom-resource", MainView(model: model))
        }

        await model.run(command: "pods")
        try await scene(
            "command-field", size: NSSize(width: 372, height: 250),
            CompletionList(types: model.completions(for: "s"), highlighted: 0) { _ in })

        if demo, let cluster = model.activeCluster {
            let services = model.types.first { $0.isService }
            let pods = model.types.first { $0.isPod }
            // Port 0 lets the system pick, so the scene renders even when 8080 is taken.
            if let services, let pods {
                _ = try? await app.forwards.start(cluster: cluster, target: ObjectRef(type: services, namespace: "payments", name: "checkout-api"), remotePort: 80, localPort: 0)
                _ = try? await app.forwards.start(cluster: cluster, target: ObjectRef(type: pods, namespace: "payments", name: "ledger-0"), remotePort: 5432, localPort: 0)
            }
        }
        await model.run(command: "pf")
        try await scene("port-forwards", MainView(model: model))

        if let ref = model.types.first(where: \.isService).map({ ObjectRef(type: $0, namespace: "payments", name: "checkout-api") }), demo {
            try await scene(
                "port-forward-sheet", size: NSSize(width: 400, height: 260),
                StartForwardSheet(target: ref) { [ForwardPort(number: 80, name: "http"), ForwardPort(number: 9901, name: "admin")] } start: { _, _ in })
        }
        app.settings.setReadOnly(true, context: context.name)
        try await scene("settings", size: NSSize(width: 480, height: 320), SettingsView(app: app))

        await model.disconnect()
        await app.shutdown()
    }

    private static func snapshot(_ view: some View, size: NSSize, dark: Bool, settle: Duration, to url: URL) async throws {
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        // The window's appearance alone leaves system label colors in the app's appearance.
        let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        NSApp.appearance = appearance
        window.appearance = appearance
        window.contentView = NSHostingView(
            rootView: view.frame(width: size.width, height: size.height)
                .preferredColorScheme(dark ? .dark : .light)
                .environment(\.rendersOffscreen, true))
        // Toolbar materials draw only in a window that is on screen, so the window is ordered
        // in beyond the screen's edge.
        window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        window.orderFrontRegardless()
        window.layoutIfNeeded()
        try await Task.sleep(for: settle)
        window.layoutIfNeeded()

        guard let target = window.contentView?.superview ?? window.contentView,
              let bitmap = target.bitmapImageRepForCachingDisplay(in: target.bounds) else { return }
        // System label colors resolve against the drawing appearance, not the window's.
        appearance?.performAsCurrentDrawingAppearance {
            target.cacheDisplay(in: target.bounds, to: bitmap)
        }

        try bitmap.representation(using: .png, properties: [:])?.write(to: url)
        window.close()
    }
}
