import Foundation
import KubeKit
import Observation

/// Tells `AppModel` where to load its contexts from.
public enum ContextSource {
    /// `AppModel` uses the invented contexts and clusters from `DemoCluster`.
    case demo
    /// A closure that loads one or more kubeconfigs. `AppModel` calls it at launch and on every
    /// reload. It keeps the kubeconfigs separate, so two of them can use the same user or cluster
    /// name. If several kubeconfigs define the same context name, `AppModel`
    /// uses the first.
    case kubeconfigs(@MainActor () throws -> [Kubeconfig])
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

    private var kubeconfigs: [Kubeconfig] = []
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
        guard case .kubeconfigs(let load) = source else {
            contexts = DemoCluster.contexts
            currentContext = contexts.first?.name
            return
        }
        do {
            kubeconfigs = try load()
            var seen = Set<String>()
            contexts = kubeconfigs.flatMap(\.contexts).filter { seen.insert($0.name).inserted }
            currentContext = kubeconfigs.lazy.compactMap(\.current).first
            kubeconfigProblem = contexts.isEmpty && !kubeconfigs.isEmpty ? "The kubeconfig defines no contexts." : nil
        } catch {
            // Without this, `connect` could still use the credentials from the last load.
            kubeconfigs = []
            contexts = []
            currentContext = nil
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
            // Compares names instead of whole contexts, because a reload can change a context's
            // namespace while a window still has the old value.
            guard let kubeconfig = kubeconfigs.first(where: { $0.contexts.contains { $0.name == context.name } }) else {
                throw KubeconfigError.unusableContext(context.name)
            }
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

    /// Closes the client for a context, so the next `connect` uses the credentials from the last
    /// reload. Disconnect every window that uses the context first.
    public func closeClient(for context: String) async {
        await clusters.removeValue(forKey: context)?.shutdown()
    }

    /// Stops every port-forward and closes every client. Call once, when the app quits.
    public func shutdown() async {
        forwards.stopAll()
        let open = clusters.values
        clusters = [:]
        for cluster in open { await cluster.shutdown() }
    }
}
