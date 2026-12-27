import Foundation

/// Everything Binnacle asks of one cluster. ``LiveCluster`` talks to an API server, and
/// ``DemoCluster`` serves invented data for screenshots, docs, and tests.
public protocol ClusterClient: Sendable {
    var context: ContextInfo { get }

    /// The server's version, such as `v1.33.2`.
    func serverVersion() async throws -> String
    /// Every type the server can list, from API discovery.
    func resourceTypes() async throws -> [ResourceType]
    func namespaces() async throws -> [String]

    /// Lists a type as a table. A nil namespace lists across namespaces. The server applies the
    /// selectors, such as `app=checkout` or `spec.nodeName=ip-10-0-1-42`. Pod and Node rows
    /// include their ``Allotment``.
    func table(_ type: ResourceType, namespace: String?, labelSelector: String?, fieldSelector: String?) async throws -> ResourceTable
    /// Fetches current CPU and memory use from the metrics API, keyed by ``ResourceTable/Row/metricsKey``.
    /// Throws when the cluster has no metrics-server.
    func usage(of kind: MeteredKind, namespace: String?) async throws -> [String: ComputeAmounts]
    /// Yields each time an object of the type is added, changed, or removed. The stream ends when
    /// the consumer stops iterating. With a label selector, it yields only for matching objects.
    func changes(_ type: ResourceType, namespace: String?, labelSelector: String?) -> AsyncStream<Void>

    func object(_ ref: ObjectRef) async throws -> JSONValue
    func yaml(_ ref: ObjectRef) async throws -> String
    /// The events that name the object, as a table.
    func events(for ref: ObjectRef) async throws -> ResourceTable
    /// The pods behind an object: the pod itself, or the pods a workload or service selects.
    func pods(for ref: ObjectRef) async throws -> [PodInfo]

    func delete(_ ref: ObjectRef) async throws
    /// Restarts a workload's pods by stamping its pod template, as `kubectl rollout restart` does.
    func restart(_ ref: ObjectRef) async throws
    func scale(_ ref: ObjectRef, replicas: Int) async throws
    /// Replaces an object with edited YAML and returns the result as YAML. The server rejects unknown
    /// fields. It returns 409 if the YAML's `metadata.resourceVersion` isn't the object's current
    /// version. The server skips that check when the YAML has no version, so call
    /// ``checkResourceVersion(ofDraft:matches:)`` first. In a dry run, the server runs every check
    /// without saving the object.
    func update(_ ref: ObjectRef, yaml: String, dryRun: Bool) async throws -> String

    /// Streams a container's log lines, each prefixed with its timestamp.
    func logs(pod: PodInfo, options: LogOptions) async throws -> AsyncThrowingStream<String, Error>
    /// Opens a tunnel to a pod port.
    func forward(pod: PodInfo, port: Int) async throws -> any ForwardConnection
    /// Runs a command in a container, with or without a terminal attached.
    func exec(pod: PodInfo, container: String, command: [String], terminal: Bool) async throws -> any ExecConnection
    /// Checks whether the shell that ``ExecFrame/shell(marker:)`` started is waiting at its prompt.
    func shellActivity(pod: PodInfo, container: String, marker: String) async -> ShellActivity

    /// Closes the cluster's connections. Call it before dropping the last reference.
    func shutdown() async
}

public enum ClusterError: Error, LocalizedError, Equatable {
    case noReadyPod(String)
    case unsupported(String)

    public var errorDescription: String? {
        switch self {
        case .noReadyPod(let name): "\(name) has no ready pod to connect to."
        case .unsupported(let what): what
        }
    }
}

/// JSON bodies for the requests that change a workload.
public enum Patch {
    /// A strategic merge patch that sets the `restartedAt` annotation on the pod template.
    /// The changed template makes the controller roll out new pods.
    public static func restart(at date: Date) -> Data {
        let stamp = date.formatted(.iso8601)
        return Data(#"{"spec":{"template":{"metadata":{"annotations":{"kubectl.kubernetes.io/restartedAt":"\#(stamp)"}}}}}"#.utf8)
    }

    /// A merge patch for the `scale` subresource.
    public static func scale(replicas: Int) -> Data {
        Data(#"{"spec":{"replicas":\#(max(0, replicas))}}"#.utf8)
    }
}
