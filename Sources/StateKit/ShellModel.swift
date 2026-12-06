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
    /// The pod the shell runs in. Changing it opens a new shell.
    public var pod: PodInfo.ID? {
        get { chosenPod }
        set {
            guard newValue != chosenPod else { return }
            chosenPod = newValue
            Task { await connect() }
        }
    }
    /// The container the shell runs in. Nil means the pod's first container. Changing it opens a
    /// new shell.
    public var container: String? {
        get { chosenContainer }
        set {
            guard newValue != chosenContainer else { return }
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

    /// Records why the shell ended. A nil status means the connection closed without sending a
    /// `Status`.
    public func end(_ status: ExecStatus?) {
        connection?.close()
        connection = nil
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
    }

    private func connect() async {
        connection?.close()
        connection = nil
        ended = nil
        attempt += 1
        let attempt = attempt
        guard let cluster, let pod = activePod, let container = activeContainer else { return }
        do {
            let opened = try await cluster.exec(pod: pod, container: container, command: ExecFrame.shell)
            // Close the connection if a later `connect` or `close` ran while `exec` was waiting.
            guard attempt == self.attempt else { return opened.close() }
            problem = nil
            connection = opened
            connectionID += 1
        } catch {
            guard attempt == self.attempt else { return }
            problem = error.localizedDescription
        }
    }
}
