import Foundation
import KubeKit
import Observation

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
    /// With demo data, no kubeconfig is read and no cluster is contacted.
    public let isDemo: Bool

    public init(settings: Settings = Settings(), demo: Bool = false) {
        self.settings = settings
        isDemo = demo
        reloadKubeconfig()
    }

    public func reloadKubeconfig() {
        if isDemo {
            contexts = DemoCluster.contexts
            currentContext = contexts.first?.name
            return
        }
        do {
            let loaded = try Kubeconfig.load()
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

    /// Opens a connection to a context. A context with an exec plugin runs it here, off the main
    /// actor, because a plugin such as `aws eks get-token` can take seconds.
    public func connect(to context: ContextInfo) async throws -> any ClusterClient {
        if isDemo { return DemoCluster(context: context) }
        guard let kubeconfig else { throw KubeconfigError.unusableContext(context.name) }
        return try await Task.detached { try LiveCluster(kubeconfig: kubeconfig, context: context) }.value
    }
}
