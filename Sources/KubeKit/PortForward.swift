import Foundation
import Network
import Synchronization

/// The API server's WebSocket port-forward protocol, `v4.channel.k8s.io`.
///
/// Every binary message starts with a channel byte. For one forwarded port, channel 0 carries
/// data and channel 1 carries an error message from the kubelet. The first message the server
/// sends on each channel holds only the port number, as two little-endian bytes.
public enum PortForwardFrame: Sendable, Equatable {
    case data(Data)
    case error(String)
    /// The port announcement that opens a channel. It carries no payload.
    case opened(channel: UInt8)

    public static let subprotocol = "v4.channel.k8s.io"

    /// A stateful decoder for one connection, because the meaning of a message depends on whether
    /// its channel has been opened yet.
    public struct Decoder: Sendable {
        private var opened: Set<UInt8> = []

        public init() {}

        /// Decodes one message. Returns nil for an empty message or a channel this protocol doesn't use.
        public mutating func decode(_ message: Data) -> PortForwardFrame? {
            guard let channel = message.first, channel <= 1 else { return nil }
            let payload = message.dropFirst()
            if opened.insert(channel).inserted { return .opened(channel: channel) }
            return channel == 0 ? .data(Data(payload)) : .error(String(decoding: payload, as: UTF8.self))
        }
    }

    /// Wraps bytes from the local client for the data channel.
    public static func encode(_ data: Data) -> Data {
        Data([0]) + data
    }
}

/// One tunnel to a pod port. Each local TCP connection gets its own.
public protocol ForwardConnection: Sendable {
    func send(_ data: Data) async throws
    /// The next frame from the pod. Throws when the tunnel closes.
    func receive() async throws -> PortForwardFrame?
    func close()
}

/// A WebSocket to the API server's `portforward` subresource.
final class WebSocketForwardConnection: ForwardConnection {
    private let task: URLSessionWebSocketTask
    private let decoder = Mutex(PortForwardFrame.Decoder())

    init(task: URLSessionWebSocketTask) {
        self.task = task
        task.resume()
    }

    func send(_ data: Data) async throws {
        try await task.send(.data(PortForwardFrame.encode(data)))
    }

    func receive() async throws -> PortForwardFrame? {
        guard case .data(let message) = try await task.receive() else { return nil }
        return decoder.withLock { $0.decode(message) }
    }

    func close() {
        task.cancel(with: .normalClosure, reason: nil)
    }
}

/// Listens on a local port and tunnels each connection to a pod.
public final class PortForwarder: Sendable {
    public struct Counters: Sendable, Equatable {
        public var bytesIn = 0
        public var bytesOut = 0
        public var connections = 0
        public var lastError: String?
    }

    public let localPort: Int
    private let listener: NWListener
    private let connect: @Sendable () async throws -> any ForwardConnection
    private let counters = Mutex(Counters())
    /// The local connections being served, so `stop()` can close them.
    private let open = Mutex<[NWConnection]>([])
    private let queue = DispatchQueue(label: "com.coderinserepeat.binnacle.forward")

    public var snapshot: Counters { counters.withLock { $0 } }

    /// Starts listening on `127.0.0.1`.
    ///
    /// - Parameters:
    ///   - localPort: The port to listen on. 0 lets the system pick a free one.
    ///   - connect: Opens a tunnel. It runs once per local connection, so a forward to a service
    ///     can pick a pod that is ready now.
    /// - Throws: `NWError` when the port is taken or not allowed.
    public init(localPort: Int, connect: @escaping @Sendable () async throws -> any ForwardConnection) async throws {
        self.connect = connect
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: UInt16(localPort)) ?? .any)
        parameters.allowLocalEndpointReuse = true
        let listener = try NWListener(using: parameters)
        self.listener = listener

        let started = AsyncThrowingStream<Int, Error>.makeStream()
        listener.stateUpdateHandler = { state in
            switch state {
            case .ready:
                started.continuation.yield(Int(listener.port?.rawValue ?? 0))
                started.continuation.finish()
            case .failed(let error):
                started.continuation.finish(throwing: error)
            case .cancelled:
                started.continuation.finish()
            default:
                break
            }
        }
        // `self` isn't available to closures until every property is set, so the handler is installed below.
        let pending = Mutex<[NWConnection]>([])
        listener.newConnectionHandler = { connection in pending.withLock { $0.append(connection) } }
        listener.start(queue: queue)

        var port = 0
        for try await value in started.stream { port = value }
        guard port != 0 else {
            listener.cancel()
            throw CancellationError()
        }
        self.localPort = port

        listener.newConnectionHandler = { [weak self] connection in self?.serve(connection) }
        for connection in pending.withLock({ $0 }) { serve(connection) }
    }

    /// Stops listening and closes the connections already open.
    public func stop() {
        listener.cancel()
        for connection in open.withLock({ $0 }) { connection.cancel() }
    }

    private func serve(_ local: NWConnection) {
        counters.withLock { $0.connections += 1 }
        open.withLock { $0.append(local) }
        local.start(queue: queue)
        Task {
            defer { open.withLock { $0.removeAll { $0 === local } } }
            let remote: any ForwardConnection
            do {
                remote = try await connect()
            } catch {
                counters.withLock { $0.lastError = error.localizedDescription }
                local.cancel()
                return
            }
            await withTaskGroup(of: Void.self) { group in
                // A client may finish sending and still wait for the reply, so the connection
                // closes when the pod's side ends, or when `stop()` cancels the local side.
                group.addTask { await self.pumpOut(from: local, to: remote) }
                await self.pumpIn(from: remote, to: local)
                remote.close()
                local.cancel()
            }
        }
    }

    /// Local client to pod.
    private func pumpOut(from local: NWConnection, to remote: any ForwardConnection) async {
        while true {
            let chunk: Data? = await withCheckedContinuation { continuation in
                local.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { data, _, isComplete, error in
                    continuation.resume(returning: error == nil && !(isComplete && data == nil) ? data ?? Data() : nil)
                }
            }
            guard let chunk else { return }
            if chunk.isEmpty { continue }
            do {
                try await remote.send(chunk)
                counters.withLock { $0.bytesOut += chunk.count }
            } catch {
                return
            }
        }
    }

    /// Pod to local client.
    private func pumpIn(from remote: any ForwardConnection, to local: NWConnection) async {
        while true {
            do {
                switch try await remote.receive() {
                case .data(let data):
                    counters.withLock { $0.bytesIn += data.count }
                    // Waiting for each send keeps a slow client from queueing a whole download in memory.
                    let failure: NWError? = await withCheckedContinuation { continuation in
                        local.send(content: data, completion: .contentProcessed { continuation.resume(returning: $0) })
                    }
                    if failure != nil { return }
                case .error(let message):
                    counters.withLock { $0.lastError = message.trimmingCharacters(in: .whitespacesAndNewlines) }
                    return
                case .opened, nil:
                    continue
                }
            } catch {
                return
            }
        }
    }
}

/// A port a service exposes, and where it leads in a pod.
public struct ServicePort: Sendable, Hashable, Identifiable {
    public let name: String?
    public let port: Int
    /// The service's `targetPort`: a number, or the name of a container port.
    public let target: Target

    public enum Target: Sendable, Hashable {
        case number(Int)
        case named(String)
    }

    public var id: Int { port }

    public init(name: String?, port: Int, target: Target) {
        self.name = name
        self.port = port
        self.target = target
    }

    public static func ports(ofService object: JSONValue) -> [ServicePort] {
        object.spec.ports.array
            .filter { ($0["protocol"].string ?? "TCP") == "TCP" }
            .compactMap { entry in
                guard let port = entry.port.int else { return nil }
                let target: Target = entry.targetPort.string.map(Target.named) ?? .number(entry.targetPort.int ?? port)
                return ServicePort(name: entry.name.string, port: port, target: target)
            }
    }

    /// The container port this service port reaches in a pod. Nil when the service names a port
    /// the pod doesn't declare.
    public func containerPort(in pod: PodInfo) -> Int? {
        switch target {
        case .number(let number): number
        case .named(let name): pod.ports.first { $0.name == name }?.number
        }
    }
}
