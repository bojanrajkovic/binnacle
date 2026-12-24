import Foundation
import OSLog
import Synchronization
import SwiftkubeClient
import SwiftkubeModel

/// A connection to one API server.
///
/// swiftkube loads the kubeconfig and performs discovery. ``Transport`` sends everything else:
/// tables, watches, patches, log streams, and the port-forward and exec WebSockets.
///
/// For a user with an exec plugin, ``Credentials`` runs the plugin. swiftkube's client takes a
/// fixed token, so ``kubeClient()`` replaces the client when the token changes.
public final class LiveCluster: ClusterClient {
    public let context: ContextInfo
    private let kubeconfig: Kubeconfig
    private let credentials: Credentials?
    private let current: Mutex<CurrentClient>
    private let transport: Transport
    private let log: Logger

    /// swiftkube's client and the credential it was built with.
    private struct CurrentClient {
        var client: KubernetesClient
        var credential: Credential?
    }

    /// Connects to a context. For a user with an exec plugin, this runs the plugin, which can take
    /// seconds or wait for a sign-in in the browser. On iPhone and iPad, this throws
    /// ``SignInRequired`` when the user has to sign in first.
    public convenience init(kubeconfig: Kubeconfig, context: ContextInfo, signIns: SignInStore = .keychain) async throws {
        try await self.init(kubeconfig: kubeconfig, context: context, credentials: kubeconfig.credentials(context: context.name, signIns: signIns))
    }

    init(kubeconfig: Kubeconfig, context: ContextInfo, credentials: Credentials?) async throws {
        let credential = try await credentials?.current()
        let config = try kubeconfig.clientConfig(context: context.name, credential: credential)
        self.context = context
        self.kubeconfig = kubeconfig
        self.credentials = credentials
        current = Mutex(CurrentClient(client: KubernetesClient(config: config), credential: credential))
        transport = try Transport(config: config, credentials: credentials)
        log = Logger(subsystem: "com.coderinserepeat.binnacle", category: "cluster.\(context.name)")
    }

    /// Returns swiftkube's client for the current credential. If the exec plugin has printed a new
    /// credential since the client was built, this builds a new client and shuts the old one down.
    private func kubeClient() async throws -> KubernetesClient {
        guard let credentials else { return current.withLock(\.client) }
        let credential = try await credentials.current()
        if let client = current.withLock({ $0.credential == credential ? $0.client : nil }) { return client }
        let config = try kubeconfig.clientConfig(context: context.name, credential: credential)
        let (client, replaced): (KubernetesClient, KubernetesClient?) = current.withLock { current in
            // Another caller replaced the client while this one built its config.
            if current.credential == credential { return (current.client, nil) }
            let replaced = current.client
            current = CurrentClient(client: KubernetesClient(config: config), credential: credential)
            return (current.client, replaced)
        }
        if let replaced {
            log.notice("the credential changed")
            Task { try? await replaced.shutdown() }
        }
        return client
    }

    /// Closes the connections. A cluster that is dropped without this call crashes: the HTTP
    /// client underneath swiftkube requires an explicit shutdown.
    public func shutdown() async {
        transport.invalidate()
        do {
            try await current.withLock(\.client).shutdown()
        } catch {
            log.error("shutdown failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    public func serverVersion() async throws -> String {
        try JSONValue(json: try await transport.get(path: "/version")).gitVersion.string ?? "unknown"
    }

    public func resourceTypes() async throws -> [ResourceType] {
        let lists = try await kubeClient().discoveryClient.serverResources()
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

    public func table(_ type: ResourceType, namespace: String?, labelSelector: String?, fieldSelector: String?) async throws -> ResourceTable {
        var query = [("labelSelector", labelSelector), ("fieldSelector", fieldSelector)].compactMap { name, value in
            value.map { URLQueryItem(name: name, value: $0) }
        }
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
        let path = type.path(namespace: namespace)
        let watchable = type.verbs.contains("watch")
        let transport = transport
        let log = log

        return AsyncStream { continuation in
            let task = Task {
                while !Task.isCancelled {
                    if watchable {
                        // A watch response has one JSON event per line. swiftkube's watch ends its
                        // stream whenever a network read stops partway through a line.
                        do {
                            for try await _ in try await transport.lines(path: path, query: [URLQueryItem(name: "watch", value: "true")]) {
                                continuation.yield()
                            }
                        } catch {
                            log.notice("watch on \(type.id, privacy: .public) ended: \(error.localizedDescription, privacy: .public)")
                        }
                    } else {
                        continuation.yield()
                    }
                    // Types without the watch verb are polled every five seconds. The API server
                    // closes a watch after a few minutes, and the loop restarts it after the same pause.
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
        let task = try await transport.webSocket(
            path: "/api/v1/namespaces/\(pod.namespace)/pods/\(pod.name)/portforward",
            query: [URLQueryItem(name: "ports", value: String(port))],
            protocols: [PortForwardFrame.subprotocol])
        return WebSocketForwardConnection(task: task)
    }

    public func exec(pod: PodInfo, container: String, command: [String], terminal: Bool) async throws -> any ExecConnection {
        let task = try await transport.webSocket(
            path: "/api/v1/namespaces/\(pod.namespace)/pods/\(pod.name)/exec",
            query: ExecFrame.query(container: container, command: command, terminal: terminal),
            protocols: ExecFrame.subprotocols)
        log.notice("started \(command.first ?? "", privacy: .public) in \(pod.name, privacy: .public)/\(container, privacy: .public) in \(pod.namespace, privacy: .public)")
        return WebSocketExecConnection(task: task)
    }

    public func shellActivity(pod: PodInfo, container: String, marker: String) async -> ShellActivity {
        guard let probe = try? await exec(pod: pod, container: container, command: ExecFrame.foregroundProbe(marker: marker), terminal: true) else {
            return .unknown
        }
        let activity = await ShellActivity(reading: probe)
        log.notice("the shell in \(pod.name, privacy: .public)/\(container, privacy: .public) is \(String(describing: activity), privacy: .public)")
        return activity
    }
}
