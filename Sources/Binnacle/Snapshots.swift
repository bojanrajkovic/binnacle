import AppKit
import EditUI
import ForwardsUI
import KubeKit
import ScreenCaptureKit
import StateKit
import SwiftUI
import TransferUI

/// Captures the app's screens to PNG files, so you can check layout without driving the app.
///
/// Run the built executable with `BINNACLE_SNAPSHOT_DIR=<directory>`. With `BINNACLE_DEMO=1` the
/// screens show invented data, which is what docs use. Without it they show the kubeconfig's
/// current context, and only read from it. `BINNACLE_SNAPSHOT_SCENES` takes comma-separated scene
/// name prefixes. Uses its own settings, not the app's.
///
/// Each scene opens a real window and captures it with ScreenCaptureKit, so the images show what
/// the window server draws, such as Liquid Glass and materials. Capturing needs Screen Recording
/// permission for the app that launches the executable, such as Terminal.
@MainActor
enum Snapshots {
    static func run(into directory: URL, demo: Bool) {
        let application = NSApplication.shared
        application.setActivationPolicy(.accessory)
        Task {
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                try await render(into: directory, demo: demo)
                exit(0)
            } catch {
                print("snapshot failed: \(error.localizedDescription)")
                exit(1)
            }
        }
        application.run()
    }

    enum Problem: LocalizedError {
        case noScreenRecording(Error)
        case windowNotFound

        var errorDescription: String? {
            switch self {
            case .noScreenRecording(let error):
                "can't capture windows (\(error.localizedDescription)). Allow the app that started the snapshot run, such as Terminal, in System Settings > Privacy & Security > Screen & System Audio Recording."
            case .windowNotFound:
                "ScreenCaptureKit doesn't list the snapshot window."
            }
        }
    }

    private static let size = NSSize(width: 1360, height: 860)

    private static func render(into directory: URL, demo: Bool) async throws {
        let wanted = ProcessInfo.processInfo.environment["BINNACLE_SNAPSHOT_SCENES"]?.split(separator: ",").map(String.init)

        /// `onScreen` runs once the window is up, for state that takes effect only on a view
        /// that's already showing, such as a pushed page. `cleanUp` runs after each snapshot.
        func scene(
            _ name: String, size: NSSize = size, settle: Duration = .seconds(2), _ view: some View,
            onScreen: @MainActor () async -> Void = {}, cleanUp: @MainActor () -> Void = {}
        ) async throws {
            guard wanted?.contains(where: name.hasPrefix) ?? true else { return }
            for dark in [false, true] {
                let url = directory.appending(path: "\(name)-\(dark ? "dark" : "light").png")
                try await snapshot(view, size: size, dark: dark, settle: settle, to: url, onScreen: onScreen)
                cleanUp()
                print("wrote \(url.path)")
            }
        }

        guard let defaults = UserDefaults(suiteName: "binnacle-snapshots") else { return }
        defaults.removePersistentDomain(forName: "binnacle-snapshots")
        let app = AppModel(settings: StateKit.Settings(defaults: defaults), source: demo ? .demo : .kubeconfigs { [try Kubeconfig.load()] })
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

        try await scene("pods", MainView(model: model))
        model.perform(.toggleWide)
        try await scene("pods-wide", MainView(model: model))
        model.perform(.toggleWide)
        for tab in DetailTab.object {
            try await scene("pods-\(tab.rawValue.lowercased())", settle: .seconds(tab == .logs ? 4 : 2), MainView(model: model)) {
                model.detail = tab
                await model.refreshDetail()
                // Each scene is a new window with a new terminal screen. A new screen shows
                // only what the shell prints after the screen attaches, so each scene
                // reconnects to get a prompt.
                if tab == .shell { await model.shell.reconnect() }
            }
            model.detail = nil
        }

        // The conflict scene saves a change, so these scenes run only on demo data.
        if demo {
            /// Starts an edit and makes two changes to the draft. The changes are far enough apart
            /// that the diff shows a divider between them.
            func startEdit() async -> EditModel? {
                await model.startEdit()
                model.edit?.draft.replace("checksum/config: 9b1d4e0", with: "checksum/config: 5c2e8f1")
                model.edit?.draft.replace("cpu: 250m", with: "cpu: 500m")
                return model.edit
            }
            // If the detail page is already open when a new window appears, SwiftUI pops the page,
            // and the model asks whether to discard the draft. So these scenes start the edit after
            // the window appears, and close the page before the next window opens.
            try await scene("edit", MainView(model: model)) { _ = await startEdit() } cleanUp: { model.detail = nil }
            try await scene("edit-problem", MainView(model: model)) {
                let edit = await startEdit()
                edit?.draft.replace("cpu: 500m", with: "cpu: 500m: 1")
                await edit?.check()
            } cleanUp: { model.detail = nil }

            if let edit = await startEdit(), let cluster = model.activeCluster {
                let size = NSSize(width: 720, height: 520)
                await edit.check()
                try await scene("edit-review", size: size, ReviewSheet(edit: edit) {})
                edit.cancelReview()
                let current = try await cluster.yaml(edit.target)
                _ = try await cluster.update(edit.target, yaml: current.replacing("memory: 512Mi", with: "memory: 1Gi"), dryRun: false)
                await edit.check()
                try await scene("edit-conflict", size: size, ReviewSheet(edit: edit) {})
            }
            // Setting `detail` to nil ends the edit without asking the user. `perform(.back)` would
            // ask.
            model.detail = nil
        }

        if demo { await model.setLabelChips([LabelChip("app=webhook-relay")]) }
        model.filterText = demo ? "!Running" : ""
        model.sort = TableSort(column: "Age")
        try await scene("pods-filtered", MainView(model: model))
        await model.setLabelChips([])
        model.filterText = ""
        model.sort = nil

        for name in ["deployments", "services", "nodes"] {
            await model.run(command: name)
            try await scene(name, MainView(model: model))
        }

        // Waits for the charts that the table reads from Helm's records.
        await model.run(command: "helm")
        try await scene("releases", MainView(model: model)) { try? await Task.sleep(for: .milliseconds(500)) }
        if demo {
            model.selection = model.rows.first { $0.name == "webhook-relay" }?.id
            for tab in DetailTab.release {
                try await scene("release-\(tab.rawValue.lowercased())", settle: .seconds(2), MainView(model: model)) {
                    model.detail = tab
                    await model.refreshDetail()
                } cleanUp: { model.detail = nil }
            }
            model.selection = model.rows.first { $0.name == "ledger" }?.id
            try await scene("release-rollback", settle: .seconds(2), MainView(model: model)) {
                model.detail = .history
                await model.refreshDetail()
                model.releasePage?.selection = 6
                model.releasePage?.base = .current
            } cleanUp: { model.detail = nil }
        }
        for name in demo ? ["checkout", "webhook-relay"] : [] {
            model.selection = model.rows.first { $0.name == name }?.id
            await model.openRelease()
            try await scene("release-objects-\(name)", MainView(model: model))
            await model.leaveScopes(keeping: 0)
        }

        // Shows a Deployment's pods, then the pods of a Job that a CronJob created.
        for (name, command, depth) in [("deployment-pods", "deployments", 1), ("cronjob-job-pods", "cronjobs", 2)] {
            await model.run(command: command)
            model.selection = model.rows.first { model.childKind(of: $0) != nil }?.id
            for _ in 0..<depth where model.selectedChildKind != nil { await model.openChildren() }
            if !model.scopes.isEmpty { try await scene(name, MainView(model: model)) }
        }

        // Jumps from a pod to its owner.
        await model.run(command: "pods")
        model.selection = model.rows.first { $0.owners.count == 1 }?.id
        await model.jumpToOwner()
        if !model.scopes.isEmpty { try await scene("pod-owner", MainView(model: model)) }

        // Deployments in All namespaces, to show that the Namespace column leaves room for the
        // server's columns.
        let namespace = model.namespace
        await model.run(command: "deployments")
        await model.setNamespace(.all)
        try await scene("deployments-all-namespaces", MainView(model: model))
        await model.setNamespace(namespace)

        // A custom resource type, to show that CRDs get real columns.
        if let custom = model.types.first(where: { $0.group.contains(".") && !$0.group.hasSuffix(".k8s.io") && $0.kind == "Certificate" })
            ?? model.types.first(where: { $0.group.contains(".") && !$0.group.hasSuffix(".k8s.io") }) {
            await model.show(.resource(custom))
            try await scene("custom-resource", MainView(model: model))
            // Renders the detail page in a narrow window to check that a long status truncates
            // before the kind and namespace.
            model.selection = model.rows.first?.id
            try await scene("custom-resource-describe", size: NSSize(width: 900, height: 600), MainView(model: model)) {
                model.detail = .describe
                await model.refreshDetail()
            }
            model.detail = nil
        }

        // A snapshot window never has focus, so the palette would close as soon as it appeared.
        // This scene renders only the palette's completion list.
        await model.run(command: "pods")
        try await scene(
            "command-completions", size: NSSize(width: 492, height: 250),
            CompletionList(completions: model.completions(for: "s"), highlighted: 0) { _ in }.frame(width: 480))

        // Snapshots the owner list that ⇧J offers on a ConfigMap shared by two Deployments.
        await model.run(command: "configmaps")
        model.selection = model.rows.first { $0.owners.count > 1 }?.id
        if model.selection != nil {
            try await scene(
                "owner-picker", size: NSSize(width: 492, height: 120),
                CompletionList(completions: model.completions(for: "owner "), highlighted: 0) { _ in }.frame(width: 480))
        }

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
        if let ref = model.types.first(where: \.isPod).map({ ObjectRef(type: $0, namespace: "payments", name: DemoCluster.failingPod) }), demo {
            let size = NSSize(width: 500, height: 400)
            for (name, path) in [("browse", "/app/"), ("copying", "/app/core.dump"), ("failed", "/nope/file")] {
                guard let transfer = model.transfer(for: ref) else { continue }
                try await scene("transfer-\(name)", size: size, TransferSheet(model: transfer)) {
                    // Wait until the sheet has loaded the working directory.
                    try? await Task.sleep(for: .milliseconds(300))
                    transfer.path = path
                    if name == "browse" { transfer.moveHighlight(by: 1) }
                    if name != "browse" { transfer.download(to: FileManager.default.temporaryDirectory.appending(path: "binnacle-snapshot")) }
                }
            }
        }
        app.settings.setReadOnly(true, context: context.name)
        try await scene("settings", size: NSSize(width: 480, height: 320), SettingsView(app: app))

        await model.disconnect()
        await app.shutdown()
    }

    private static func snapshot(
        _ view: some View, size: NSSize, dark: Bool, settle: Duration, to url: URL, onScreen: @MainActor () async -> Void
    ) async throws {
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
                .preferredColorScheme(dark ? .dark : .light))
        // Place the window beyond the screen's edge so it doesn't cover your work. Make it the key
        // window so selections and controls draw in their active colors.
        window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
        try await Task.sleep(for: .milliseconds(300))
        await onScreen()
        try await Task.sleep(for: settle)
        defer {
            // Removing the views ends their tasks, so a closed scene stops reading the model.
            window.contentView = nil
            window.close()
        }

        let image = try await capture(window)
        try NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: url)
    }

    /// Captures the window as the window server draws it, without its shadow or anything behind it.
    private static func capture(_ window: NSWindow) async throws -> CGImage {
        let content: SCShareableContent
        do {
            content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        } catch {
            throw Problem.noScreenRecording(error)
        }
        guard let shared = content.windows.first(where: { $0.windowID == CGWindowID(window.windowNumber) }) else {
            throw Problem.windowNotFound
        }

        let filter = SCContentFilter(desktopIndependentWindow: shared)
        let configuration = SCStreamConfiguration()
        configuration.width = Int(filter.contentRect.width * CGFloat(filter.pointPixelScale))
        configuration.height = Int(filter.contentRect.height * CGFloat(filter.pointPixelScale))
        configuration.ignoreShadowsSingleWindow = true
        configuration.showsCursor = false
        return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
    }
}
