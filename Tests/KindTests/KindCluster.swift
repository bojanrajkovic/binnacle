import Foundation
import Synchronization
import Testing
@testable import KubeKit

/// The kind cluster that `make kind-up` creates. `BINNACLE_KIND_KUBECONFIG` is the path to its
/// kubeconfig. Every suite in this target is skipped when that variable isn't set.
enum KindCluster {
    static let kubeconfigPath = ProcessInfo.processInfo.environment["BINNACLE_KIND_KUBECONFIG"]
    static var isAvailable: Bool { kubeconfigPath != nil }

    /// The context with kind's own client certificate, bound to cluster-admin.
    static let admin = "kind-binnacle-test"

    static func kubeconfig() throws -> Kubeconfig {
        let path = try #require(kubeconfigPath)
        return try Kubeconfig(documents: [String(contentsOfFile: path, encoding: .utf8)])
    }

    /// Connects to a context, runs `body`, and shuts the connection down whether or not `body`
    /// throws.
    static func with<T>(_ context: String = admin, _ body: (LiveCluster) async throws -> T) async throws -> T {
        let kubeconfig = try kubeconfig()
        return try await with(context, in: kubeconfig, credentials: kubeconfig.credentials(context: context, signIns: .memory()), body)
    }

    /// Connects to a context with the given kubeconfig and credentials, runs `body`, and shuts the
    /// connection down whether or not `body` throws.
    static func with<T>(
        _ context: String, in kubeconfig: Kubeconfig, credentials: Credentials?, _ body: (LiveCluster) async throws -> T
    ) async throws -> T {
        let info = try #require(kubeconfig.contexts.first { $0.name == context })
        let cluster = try await LiveCluster(kubeconfig: kubeconfig, context: info, credentials: credentials)
        do {
            let result = try await body(cluster)
            await cluster.shutdown()
            return result
        } catch {
            await cluster.shutdown()
            throw error
        }
    }

    /// Returns the discovered resource type whose ID is `id`, such as `pods` or `deployments.apps`.
    /// Throws if discovery doesn't list it.
    static func type(_ id: String, in cluster: LiveCluster) async throws -> ResourceType {
        try #require(try await cluster.resourceTypes().first { $0.id == id })
    }
}

/// A namespace that a test creates for itself, with a one-replica Deployment called `web`. Its
/// container prints `started`, then serves `binnacle` over HTTP on port 8080. The Debian image has
/// no HTTP server, so its container prints `started` and then sleeps.
struct TestNamespace {
    let name: String
    let deployment: ObjectRef

    static let port = 8080
    static let busybox = "busybox:1.37"
    static let debian = "debian:13-slim"

    /// Creates the namespace, waits for `web` to have a ready pod, runs `body`, and deletes the
    /// namespace whether or not `body` throws.
    static func with(image: String = busybox, _ body: (TestNamespace, LiveCluster) async throws -> Void) async throws {
        let kubeconfig = try KindCluster.kubeconfig()
        let transport = try Transport(config: kubeconfig.clientConfig(context: KindCluster.admin))
        let name = "binnacle-kt-\(UUID().uuidString.prefix(8).lowercased())"
        defer { transport.invalidate() }

        try await transport.post("/api/v1/namespaces", [
            "apiVersion": "v1", "kind": "Namespace", "metadata": ["name": name],
        ])
        do {
            try await transport.post("/apis/apps/v1/namespaces/\(name)/deployments", deployment(image: image))
            try await KindCluster.with { cluster in
                let namespace = TestNamespace(
                    name: name,
                    deployment: ObjectRef(type: try await KindCluster.type("deployments.apps", in: cluster), namespace: name, name: "web"))
                try await eventually("web has a ready pod", timeout: .seconds(120)) {
                    try await cluster.pods(for: namespace.deployment).contains(where: \.ready)
                }
                try await body(namespace, cluster)
            }
        } catch {
            _ = try? await transport.send(method: "DELETE", path: "/api/v1/namespaces/\(name)")
            throw error
        }
        _ = try await transport.send(method: "DELETE", path: "/api/v1/namespaces/\(name)")
    }

    /// Lists the ready pods that belong to the `web` Deployment.
    func readyPods(_ cluster: LiveCluster) async throws -> [PodInfo] {
        try await cluster.pods(for: deployment).filter(\.ready)
    }

    private static func deployment(image: String) -> [String: Any] {
        let probe: [String: Any] = image == busybox ? ["tcpSocket": ["port": port]] : ["exec": ["command": ["true"]]]
        return [
            "apiVersion": "apps/v1", "kind": "Deployment",
            "metadata": ["name": "web"],
            "spec": [
                "replicas": 1,
                "selector": ["matchLabels": ["app": "web"]],
                "template": [
                    "metadata": ["labels": ["app": "web"]],
                    "spec": [
                        "terminationGracePeriodSeconds": 1,
                        "containers": [[
                            "name": "web",
                            "image": image,
                            "command": ["sh", "-c", "echo binnacle > /tmp/index.html; echo started; command -v httpd >/dev/null || exec sleep 3600; exec httpd -f -p \(port) -h /tmp"],
                            "ports": [["containerPort": port]],
                            "readinessProbe": probe.merging(["periodSeconds": 1]) { $1 },
                        ]],
                    ],
                ],
            ],
        ]
    }
}

extension Transport {
    fileprivate func post(_ path: String, _ object: [String: Any]) async throws {
        _ = try await send(method: "POST", path: path, body: JSONSerialization.data(withJSONObject: object))
    }
}

struct TimedOut: Error, CustomStringConvertible {
    let what: String
    var description: String { "timed out waiting for \(what)" }
}

/// Checks `condition` every half second until it's true. Throws ``TimedOut`` after `timeout`.
func eventually(_ what: String, timeout: Duration = .seconds(60), _ condition: () async throws -> Bool) async throws {
    let deadline = ContinuousClock.now + timeout
    while ContinuousClock.now < deadline {
        if try await condition() { return }
        try await Task.sleep(for: .milliseconds(500))
    }
    throw TimedOut(what: what)
}

/// Reads a ``ClusterClient/changes(_:namespace:)`` stream in a background task and counts the
/// values it yields.
final class ChangeCounter: Sendable {
    private let count = Mutex(0)
    private let task = Mutex<Task<Void, Never>?>(nil)

    init(_ stream: AsyncStream<Void>) {
        task.withLock { task in
            task = Task { [weak self] in
                for await _ in stream { self?.count.withLock { $0 += 1 } }
            }
        }
    }

    var value: Int { count.withLock { $0 } }

    /// Cancels the reading task, so the stream ends and its watch closes.
    func stop() { task.withLock { $0?.cancel() } }
}
