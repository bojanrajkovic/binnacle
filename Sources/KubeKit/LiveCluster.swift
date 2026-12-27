import Foundation
import OSLog

/// A connection to one API server.
///
/// ``Transport`` sends every request: tables, watches, patches, log streams, and the port-forward and
/// exec WebSockets. For a user with an exec plugin, ``Credentials`` runs the plugin.
public final class LiveCluster: ClusterClient {
    public let context: ContextInfo
    private let transport: Transport
    private let log: Logger

    /// Connects to a context. For a user with an exec plugin, this runs the plugin, which can take
    /// seconds or wait for a sign-in in the browser. On iPhone and iPad, this throws
    /// ``SignInRequired`` when the user has to sign in first.
    public convenience init(kubeconfig: Kubeconfig, context: ContextInfo, signIns: SignInStore = .keychain) async throws {
        try await self.init(kubeconfig: kubeconfig, context: context, credentials: kubeconfig.credentials(context: context.name, signIns: signIns))
    }

    init(kubeconfig: Kubeconfig, context: ContextInfo, credentials: Credentials?) async throws {
        let settings = try kubeconfig.connection(context: context.name, credentials: credentials)
        _ = try await credentials?.current()
        self.context = context
        transport = Transport(settings)
        log = Logger(subsystem: "com.coderinserepeat.binnacle", category: "cluster.\(context.name)")
    }

    public func shutdown() async {
        transport.invalidate()
    }

    public func serverVersion() async throws -> String {
        try JSONValue(json: try await transport.get(path: "/version")).gitVersion.string ?? "unknown"
    }

    public func resourceTypes() async throws -> [ResourceType] {
        try await ResourceType.discover(get: { [transport] in try await transport.get(path: $0) }) { groupVersion, error in
            log.error("skipped \(groupVersion, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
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

    public func changes(_ type: ResourceType, namespace: String?, labelSelector: String?) -> AsyncStream<Void> {
        let path = type.path(namespace: namespace)
        let query = [URLQueryItem(name: "watch", value: "true")] + (labelSelector.map { [URLQueryItem(name: "labelSelector", value: $0)] } ?? [])
        // An event only signals a change, so this asks for metadata instead of whole objects. An
        // extension API server that can't send metadata alone sends whole objects.
        let accept = "application/json;as=PartialObjectMetadata;v=v1;g=meta.k8s.io,application/json"
        let watchable = type.verbs.contains("watch")
        let transport = transport
        let log = log

        return AsyncStream { continuation in
            let task = Task {
                while !Task.isCancelled {
                    if watchable {
                        // A watch response has one JSON event per line.
                        do {
                            for try await _ in try await transport.lines(path: path, query: query, accept: accept) {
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

    public func update(_ ref: ObjectRef, yaml: String, dryRun: Bool) async throws -> String {
        // By default, the server accepts a misspelled field and drops it.
        var query = [URLQueryItem(name: "fieldValidation", value: "Strict")]
        if dryRun { query.append(URLQueryItem(name: "dryRun", value: "All")) }
        let data = try await transport.send(
            method: "PUT", path: ref.path, query: query, body: Data(yaml.utf8), contentType: "application/yaml", accept: "application/yaml")
        if !dryRun { log.notice("updated \(ref.title, privacy: .public) in \(ref.namespace ?? "-", privacy: .public)") }
        return strippingManagedFields(fromYAML: String(decoding: data, as: UTF8.self))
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
