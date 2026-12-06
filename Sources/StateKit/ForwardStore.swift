import Foundation
import KubeKit
import Observation

/// One running port-forward.
public struct Forward: Identifiable, Sendable {
    public let id: UUID
    public let context: String
    /// The object the user forwarded: a pod or a service.
    public let target: ObjectRef
    /// The port on the target. For a service, its service port.
    public let remotePort: Int
    public let localPort: Int
    public var counters: PortForwarder.Counters

    public var localAddress: String { "localhost:\(localPort)" }
    public var localURL: URL? { URL(string: "http://localhost:\(localPort)") }
}

/// The app's port-forwards. They belong to the app, not to a window, and stop when it quits.
@Observable @MainActor
public final class ForwardStore {
    public private(set) var forwards: [Forward] = []
    private var forwarders: [UUID: PortForwarder] = [:]
    private var poll: Task<Void, Never>?

    public init() {}

    /// Starts listening on a local port and tunnels each connection to the target.
    ///
    /// - Parameters:
    ///   - target: A pod or a service. A service forward picks a ready pod for each connection,
    ///     or the first pod when none is ready, so it survives a pod being replaced.
    ///   - remotePort: The pod's container port, or the service's port.
    ///   - localPort: The port to listen on. 0 lets the system choose.
    /// - Throws: An `NWError` when the local port is in use.
    @discardableResult
    public func start(cluster: any ClusterClient, target: ObjectRef, remotePort: Int, localPort: Int) async throws -> Forward {
        let forwarder = try await PortForwarder(localPort: localPort) {
            let pods = try await cluster.pods(for: target)
            guard let pod = pods.first(where: \.ready) ?? pods.first else { throw ClusterError.noReadyPod(target.title) }
            var port = remotePort
            if target.type.isService {
                let ports = ServicePort.ports(ofService: try await cluster.object(target))
                port = ports.first { $0.port == remotePort }?.containerPort(in: pod) ?? remotePort
            }
            return try await cluster.forward(pod: pod, port: port)
        }
        let forward = Forward(
            id: UUID(), context: cluster.context.name, target: target, remotePort: remotePort,
            localPort: forwarder.localPort, counters: forwarder.snapshot)
        forwarders[forward.id] = forwarder
        forwards.append(forward)
        startPolling()
        return forward
    }

    public func stop(_ id: Forward.ID) {
        forwarders.removeValue(forKey: id)?.stop()
        forwards.removeAll { $0.id == id }
        if forwards.isEmpty {
            poll?.cancel()
            poll = nil
        }
    }

    public func stopAll() {
        for id in forwards.map(\.id) { stop(id) }
    }

    /// Copies each forwarder's byte counts into `forwards` once a second, while any forward runs.
    private func startPolling() {
        guard poll == nil else { return }
        poll = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self else { return }
                for index in self.forwards.indices {
                    if let snapshot = self.forwarders[self.forwards[index].id]?.snapshot, snapshot != self.forwards[index].counters {
                        self.forwards[index].counters = snapshot
                    }
                }
            }
        }
    }
}
