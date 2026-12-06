import Foundation
import OSLog
import SwiftkubeClient
import SwiftkubeModel

/// A connection to one API server.
///
/// swiftkube loads the kubeconfig, runs exec plugins, performs discovery, and holds the watch
/// connections with their reconnects. ``Transport`` sends everything swiftkube has no call for:
/// tables, patches, log streams, and the port-forward WebSocket.
public final class LiveCluster: ClusterClient {
    public let context: ContextInfo
    private let client: KubernetesClient
    private let transport: Transport
    private let log: Logger

    /// Connects to a context. This runs the context's exec plugin when it has one, which can take
    /// seconds, so call it off the main actor.
    public init(kubeconfig: Kubeconfig, context: ContextInfo) throws {
        let config = try kubeconfig.clientConfig(context: context.name)
        self.context = context
        client = KubernetesClient(config: config)
        transport = try Transport(config: config)
        log = Logger(subsystem: "com.coderinserepeat.binnacle", category: "cluster.\(context.name)")
    }

    /// Closes the connections. A cluster that is dropped without this call crashes: the HTTP
    /// client underneath swiftkube requires an explicit shutdown.
    public func shutdown() async {
        transport.invalidate()
        do {
            try await client.shutdown()
        } catch {
            log.error("shutdown failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    public func serverVersion() async throws -> String {
        try JSONValue(json: try await transport.get(path: "/version")).gitVersion.string ?? "unknown"
    }

    public func resourceTypes() async throws -> [ResourceType] {
        let lists = try await client.discoveryClient.serverResources()
        return ResourceType.catalog(from: lists.map { list in
            (list.groupVersion, list.resources.map {
                DiscoveredResource(name: $0.name, kind: $0.kind, namespaced: $0.namespaced, shortNames: $0.shortNames ?? [], verbs: $0.verbs)
            })
        })
    }

    public func namespaces() async throws -> [String] {
        let list = try JSONValue(json: try await transport.get(path: "/api/v1/namespaces"))
        return list.items.array.compactMap(\.metadata.name.string).sorted()
    }

    public func table(_ type: ResourceType, namespace: String?, labelSelector: String?) async throws -> ResourceTable {
        var query = labelSelector.map { [URLQueryItem(name: "labelSelector", value: $0)] } ?? []
        // Usage percentages need the pod's requests and limits or the node's allocatable
        // resources, and only the whole object includes them.
        if MeteredKind(type) != nil { query.append(URLQueryItem(name: "includeObject", value: "Object")) }
        let data = try await transport.get(path: type.path(namespace: namespace), query: query, accept: ResourceTable.acceptHeader)
        return try ResourceTable(json: data)
    }

    public func usage(of kind: MeteredKind, namespace: String?) async throws -> [String: ComputeAmounts] {
        try Metrics.usage(json: try await transport.get(path: Metrics.path(for: kind, namespace: namespace)))
    }

    public func changes(_ type: ResourceType, namespace: String?) -> AsyncStream<Void> {
        let gvr = GroupVersionResource(group: type.group, version: type.version, resource: type.resource)
        let selector: NamespaceSelector = type.namespaced ? namespace.map(NamespaceSelector.namespace) ?? .allNamespaces : .allNamespaces
        let watchable = type.verbs.contains("watch")
        let client = client
        let log = log

        return AsyncStream { continuation in
            let task = Task {
                while !Task.isCancelled {
                    if watchable {
                        do {
                            // swiftkube reconnects a dropped watch itself. The stream ends only when
                            // its retries run out.
                            let watch = try await client.for(gvr: gvr).watch(in: selector)
                            // swiftkube's watch stays connected until it is cancelled by name.
                            try await withTaskCancellationHandler {
                                for try await _ in await watch.start() { continuation.yield() }
                            } onCancel: {
                                Task { await watch.cancel() }
                            }
                        } catch {
                            log.notice("watch on \(type.id, privacy: .public) ended: \(error.localizedDescription, privacy: .public)")
                        }
                    } else {
                        continuation.yield()
                    }
                    // A type without watch is polled. A watch that ended is restarted after the same pause.
                    try? await Task.sleep(for: .seconds(5))
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    public func object(_ ref: ObjectRef) async throws -> JSONValue {
        try JSONValue(json: try await transport.get(path: ref.path))
    }

    public func yaml(_ ref: ObjectRef) async throws -> String {
        let data = try await transport.get(path: ref.path, accept: "application/yaml")
        return strippingManagedFields(fromYAML: String(decoding: data, as: UTF8.self))
    }

    public func events(for ref: ObjectRef) async throws -> ResourceTable {
        let events = ResourceType(group: "", version: "v1", resource: "events", kind: "Event", namespaced: true)
        var selector = "involvedObject.name=\(ref.name),involvedObject.kind=\(ref.type.kind)"
        if let namespace = ref.namespace { selector += ",involvedObject.namespace=\(namespace)" }
        let data = try await transport.get(
            path: events.path(namespace: ref.namespace), query: [URLQueryItem(name: "fieldSelector", value: selector)],
            accept: ResourceTable.acceptHeader)
        return try ResourceTable(json: data)
    }

    public func pods(for ref: ObjectRef) async throws -> [PodInfo] {
        let object = try await object(ref)
        if ref.type.isPod { return [PodInfo(object: object)] }
        guard let selector = podSelector(for: object) else { return [] }
        let pods = ResourceType(group: "", version: "v1", resource: "pods", kind: "Pod", namespaced: true)
        let data = try await transport.get(path: pods.path(namespace: ref.namespace), query: [URLQueryItem(name: "labelSelector", value: selector)])
        return try JSONValue(json: data).items.array.map(PodInfo.init(object:)).sorted { $0.name < $1.name }
    }

    public func delete(_ ref: ObjectRef) async throws {
        // Background deletion removes what the object owns, such as a Job's pods. It is what
        // `kubectl delete` asks for; the API server's own default for a Job leaves them.
        _ = try await transport.send(method: "DELETE", path: ref.path, body: Data(#"{"propagationPolicy":"Background"}"#.utf8))
        log.notice("deleted \(ref.title, privacy: .public) in \(ref.namespace ?? "-", privacy: .public)")
    }

    public func restart(_ ref: ObjectRef) async throws {
        _ = try await transport.send(method: "PATCH", path: ref.path, body: Patch.restart(at: .now), contentType: "application/strategic-merge-patch+json")
        log.notice("restarted \(ref.title, privacy: .public) in \(ref.namespace ?? "-", privacy: .public)")
    }

    public func scale(_ ref: ObjectRef, replicas: Int) async throws {
        let path = ref.type.path(namespace: ref.namespace, name: ref.name, subresource: "scale")
        _ = try await transport.send(method: "PATCH", path: path, body: Patch.scale(replicas: replicas), contentType: "application/merge-patch+json")
        log.notice("scaled \(ref.title, privacy: .public) to \(replicas)")
    }

    public func logs(pod: PodInfo, options: LogOptions) async throws -> AsyncThrowingStream<String, Error> {
        try await transport.lines(path: "/api/v1/namespaces/\(pod.namespace)/pods/\(pod.name)/log", query: options.query)
    }

    public func forward(pod: PodInfo, port: Int) async throws -> any ForwardConnection {
        let task = try transport.webSocket(
            path: "/api/v1/namespaces/\(pod.namespace)/pods/\(pod.name)/portforward",
            query: [URLQueryItem(name: "ports", value: String(port))],
            protocols: [PortForwardFrame.subprotocol])
        return WebSocketForwardConnection(task: task)
    }

    public func exec(pod: PodInfo, container: String, command: [String]) async throws -> any ExecConnection {
        let task = try transport.webSocket(
            path: "/api/v1/namespaces/\(pod.namespace)/pods/\(pod.name)/exec",
            query: ExecFrame.query(container: container, command: command),
            protocols: ExecFrame.subprotocols)
        log.notice("started \(command.first ?? "", privacy: .public) in \(pod.name, privacy: .public)/\(container, privacy: .public) in \(pod.namespace, privacy: .public)")
        return WebSocketExecConnection(task: task)
    }

    public func shellActivity(pod: PodInfo, container: String, marker: String) async -> ShellActivity {
        guard let probe = try? await exec(pod: pod, container: container, command: ExecFrame.foregroundProbe(marker: marker)) else {
            return .unknown
        }
        let activity = await ShellActivity(reading: probe)
        log.notice("the shell in \(pod.name, privacy: .public)/\(container, privacy: .public) is \(String(describing: activity), privacy: .public)")
        return activity
    }
}
