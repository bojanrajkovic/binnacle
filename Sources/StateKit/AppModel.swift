import Foundation
import KubeKit
import Observation

/// Tells `AppModel` where to load its contexts from.
public enum ContextSource {
    /// `AppModel` uses the invented contexts and clusters from `DemoCluster`.
    case demo
    /// A closure that loads a kubeconfig. `AppModel` calls it at launch and on every reload.
    case kubeconfig(@MainActor () throws -> Kubeconfig)
}

/// State every window shares: the kubeconfig's contexts, the preferences, and the port-forwards.
@Observable @MainActor
public final class AppModel {
    public private(set) var contexts: [ContextInfo] = []
    public private(set) var currentContext: String?
    /// Why the kubeconfig couldn't be read. Nil when it loaded.
    public private(set) var kubeconfigProblem: String?
    public let settings: Settings
    public let forwards = ForwardStore()

    private var kubeconfig: Kubeconfig?
    /// One client per context, shared by every window on it and by its port-forwards. A client
    /// stays open until the app quits, so closing a window can't cut a forward off.
    private var clusters: [String: any ClusterClient] = [:]
    private let source: ContextSource

    public init(settings: Settings = Settings(), source: ContextSource) {
        self.settings = settings
        self.source = source
        reloadKubeconfig()
    }

    public func reloadKubeconfig() {
        guard case .kubeconfig(let load) = source else {
            contexts = DemoCluster.contexts
            currentContext = contexts.first?.name
            return
        }
        do {
            let loaded = try load()
            kubeconfig = loaded
            contexts = loaded.contexts
            currentContext = loaded.current
            kubeconfigProblem = contexts.isEmpty ? "The kubeconfig defines no contexts." : nil
        } catch {
            contexts = []
            kubeconfigProblem = error.localizedDescription
        }
    }

    /// The context a new window opens on: the last one used, else the kubeconfig's current one.
    public var initialContext: ContextInfo? {
        let preferred = [settings.lastContext, currentContext].compactMap(\.self)
        return preferred.lazy.compactMap { name in self.contexts.first { $0.name == name } }.first ?? contexts.first
    }

    /// The client for a context, opened on first use. A context with an exec plugin runs it here,
    /// off the main actor, because a plugin such as `aws eks get-token` can take seconds.
    public func connect(to context: ContextInfo) async throws -> any ClusterClient {
        if let cluster = clusters[context.name] { return cluster }
        let opened: any ClusterClient
        if case .demo = source {
            opened = DemoCluster(context: context)
        } else {
            guard let kubeconfig else { throw KubeconfigError.unusableContext(context.name) }
            opened = try await LiveCluster(kubeconfig: kubeconfig, context: context)
        }
        // Another window opened the same context while this one waited.
        if let cluster = clusters[context.name] {
            await opened.shutdown()
            return cluster
        }
        clusters[context.name] = opened
        return opened
    }

    /// Stops every port-forward and closes every client. Call once, when the app quits.
    public func shutdown() async {
        forwards.stopAll()
        let open = clusters.values
        clusters = [:]
        for cluster in open { await cluster.shutdown() }
    }
}
