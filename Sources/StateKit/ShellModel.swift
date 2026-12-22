import Foundation
import KubeKit
import Observation

/// The Shell tab's state: which pod and container the shell runs in, and its connection.
///
/// The model owns the connection, so the shell keeps running while the page shows another tab.
/// `WindowModel` closes the connection when the detail page closes or moves to another object.
@Observable @MainActor
public final class ShellModel {
    /// The object the shell belongs to: a pod, or a workload or service whose pods it can run in.
    public private(set) var target: ObjectRef?
    public private(set) var pods: [PodInfo] = []
    /// The pod the shell runs in. Changing it opens a new shell, except in a read-only context.
    public var pod: PodInfo.ID? {
        get { chosenPod }
        set {
            guard newValue != chosenPod, readOnly == nil else { return }
            chosenPod = newValue
            Task { await connect() }
        }
    }
    /// The container the shell runs in. Nil means the pod's first container. Changing it opens a
    /// new shell, except in a read-only context.
    public var container: String? {
        get { chosenContainer }
        set {
            guard newValue != chosenContainer, readOnly == nil else { return }
            chosenContainer = newValue
            Task { await connect() }
        }
    }
    private var chosenPod: PodInfo.ID?
    private var chosenContainer: String?
    /// The connection to the shell, or nil before it connects and after it closes.
    public private(set) var connection: (any ExecConnection)?
    /// `connect()` increments this for each new connection, so `ShellView` starts a new terminal
    /// screen.
    public private(set) var connectionID = 0
    /// `connect()` and `close()` increment this. A connect that finishes after a newer one sees a
    /// different value and drops its connection.
    private var attempt = 0
    /// Why the shell couldn't open.
    public private(set) var problem: String?
    /// Why the shell ended, once it has.
    public private(set) var ended: String?
    /// Whether the terminal has keyboard focus. `ShellView` sets it. While it's true and the Shell tab
    /// is showing, `windowKeys` ignores every key.
    public var terminalHasFocus = false
    /// Why the context refuses new shells, or nil when it allows them. `WindowModel` sets it.
    public private(set) var readOnly: String?
    /// Why the shell stayed open when the context became read-only.
    private var keptOpen: String?
    /// The value of `BINNACLE_SHELL` in the open shell's environment, which the foreground probe
    /// looks for.
    private var marker = ""

    private var cluster: (any ClusterClient)?

    public init() {}

    public var activePod: PodInfo? { pods.first { $0.id == pod } }
    public var containers: [String] { activePod?.containers ?? [] }
    public var activeContainer: String? { container ?? containers.first }

    /// Finds the object's pods and opens a shell in the first ready one.
    public func open(_ ref: ObjectRef, cluster: any ClusterClient) async {
        close()
        self.cluster = cluster
        target = ref
        do {
            let found = try await cluster.pods(for: ref)
            // Stop if a later `open` or `close` ran while `pods(for:)` was waiting.
            guard target == ref else { return }
            pods = found
            if found.isEmpty { problem = "\(ref.title) has no pods." }
        } catch {
            guard target == ref else { return }
            problem = error.localizedDescription
        }
        chosenContainer = nil
        chosenPod = (pods.first(where: \.ready) ?? pods.first)?.id
        await connect()
    }

    /// Ends the shell and opens a new one in the same container.
    public func reconnect() async {
        await connect()
    }

    /// The note that the tab shows above the terminal, or nil.
    public var note: String? {
        if let keptOpen { return keptOpen }
        guard connection == nil, target != nil, problem == nil else { return nil }
        return ended ?? readOnly
    }

    /// Whether the tab shows the Reconnect button.
    public var canReconnect: Bool { connection == nil && ended != nil && readOnly == nil }

    /// Records why the shell with the given connection ID ended. A nil status means the connection
    /// closed without sending a `Status`. Ignores the call when a newer connection replaced that one
    /// or Binnacle already closed it.
    public func end(_ status: ExecStatus?, connection id: Int) {
        guard id == connectionID, let connection else { return }
        connection.close()
        self.connection = nil
        keptOpen = nil
        ended = switch status {
        case .exited(let code): "The shell exited with code \(code)."
        case .failed(let message): message
        case nil: "The connection closed."
        }
    }

    public func close() {
        connection?.close()
        connection = nil
        attempt += 1
        cluster = nil
        target = nil
        pods = []
        chosenPod = nil
        chosenContainer = nil
        problem = nil
        ended = nil
        keptOpen = nil
    }

    /// Records whether the context refuses new shells. When the context starts refusing them,
    /// `setReadOnly` closes an open shell that's waiting at its prompt. The shell stays open if
    /// it's running a command or if the probe fails, so a long job keeps running.
    public func setReadOnly(_ refusal: String?) async {
        guard refusal != readOnly else { return }
        readOnly = refusal
        keptOpen = nil
        guard let refusal, connection != nil, let cluster, let pod = activePod, let container = activeContainer else {
            return
        }
        let attempt = attempt
        let activity = await cluster.shellActivity(pod: pod, container: container, marker: marker)
        // The shell ended or changed, or the setting changed back, while the probe ran.
        guard attempt == self.attempt, connection != nil, readOnly == refusal else { return }
        apply(activity, refusal: refusal)
    }

    /// Closes an idle shell, or records why the shell stays open.
    func apply(_ activity: ShellActivity, refusal: String) {
        switch activity {
        case .idle:
            connection?.close()
            connection = nil
            ended = "Binnacle closed the shell because \(refusal)"
        case .busy:
            keptOpen = "\(refusal) The shell stays open because a command is running."
        case .unknown:
            keptOpen = "\(refusal) The shell stays open because Binnacle can't tell whether a command is running."
        }
    }

    private func connect() async {
        // In a read-only context, `connect` leaves the current shell open and returns without
        // opening another.
        guard readOnly == nil else { return }
        connection?.close()
        connection = nil
        ended = nil
        keptOpen = nil
        attempt += 1
        let attempt = attempt
        guard let cluster, let pod = activePod, let container = activeContainer else { return }
        let marker = UUID().uuidString
        do {
            let opened = try await cluster.exec(pod: pod, container: container, command: ExecFrame.shell(marker: marker), terminal: true)
            // Close the connection if a later `connect` or `close` ran while `exec` was waiting.
            guard attempt == self.attempt else { return opened.close() }
            problem = nil
            connection = opened
            self.marker = marker
            connectionID += 1
        } catch {
            guard attempt == self.attempt else { return }
            problem = error.localizedDescription
        }
    }
}
