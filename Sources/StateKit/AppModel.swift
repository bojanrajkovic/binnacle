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
    /// A closure that reads the Keychain of an iPhone or iPad.
    case device(@MainActor () throws -> DeviceContexts)
}

/// State every window shares: the kubeconfig's contexts, the preferences, and the port-forwards.
@Observable @MainActor
public final class AppModel {
    public private(set) var contexts: [ContextInfo] = []
    public private(set) var currentContext: String?
    /// Why the kubeconfig couldn't be read. Nil when it loaded.
    public private(set) var kubeconfigProblem: String?
    /// Why the last change to iCloud Keychain failed. Nil when it worked.
    public private(set) var syncProblem: String?
    public let settings: Settings
    public let forwards = ForwardStore()

    private var kubeconfigs: [Kubeconfig] = []
    /// One client per context, shared by every window on it and by its port-forwards. A client
    /// stays open until the app quits, so closing a window can't cut a forward off.
    private var clusters: [String: any ClusterClient] = [:]
    private let source: ContextSource
    /// The store for the contexts that the Mac app syncs. Nil on iPhone and iPad, and with demo
    /// data.
    private let syncStore: SyncedContextStore?
    /// The tokens from the user's sign-ins to OIDC providers. Only an iPhone or iPad uses them.
    private let signIns: SignInStore
    /// The contexts that the last reload read from the Keychain. Nil on the Mac and with demo data.
    private var device: DeviceContexts?
    private var readOnlyWatch: Task<Void, Never>?

    public init(settings: Settings = Settings(), source: ContextSource, syncStore: SyncedContextStore? = nil, signIns: SignInStore = .keychain) {
        self.settings = settings
        self.source = source
        self.signIns = signIns
        self.syncStore = syncStore
        reloadKubeconfig()
        if syncStore != nil { syncReadOnlyChanges() }
    }

    public func reloadKubeconfig() {
        do {
            switch source {
            case .demo:
                contexts = DemoCluster.contexts
                currentContext = contexts.first?.name
                return
            case .kubeconfigs(let load):
                kubeconfigs = try load()
            case .device(let load):
                let latest = try load()
                kubeconfigs = try latest.all.map(Kubeconfig.init)
                device = latest
                settings.readOnlyOnMac = Set(latest.synced.filter(\.isReadOnly).map(\.context.name))
                // If this fails, the next reload tries again.
                try? signIns.removeUnused(by: kubeconfigs)
            }
            var seen = Set<String>()
            contexts = kubeconfigs.flatMap(\.contexts).filter { seen.insert($0.name).inserted }
            currentContext = kubeconfigs.lazy.compactMap(\.current).first
            kubeconfigProblem = contexts.isEmpty && !kubeconfigs.isEmpty ? "The kubeconfig defines no contexts." : nil
            syncContexts()
        } catch {
            // Without this, `connect` could still use the credentials from the last load.
            kubeconfigs = []
            device = nil
            contexts = []
            currentContext = nil
            kubeconfigProblem = error.localizedDescription
        }
    }

    // MARK: - Syncing contexts to iPhone and iPad

    /// Starts or stops syncing this Mac's contexts. If the Keychain returns an error, the setting
    /// doesn't change and `syncProblem` contains the error message.
    public func setSyncsContexts(_ syncs: Bool) {
        do {
            try applySync(wanted: syncs ? contextsToSync ?? [] : [])
            settings.syncsContexts = syncs
            syncProblem = nil
        } catch {
            syncProblem = error.localizedDescription
            // Remove any contexts that were saved before the error.
            if syncs { try? applySync(wanted: []) }
        }
    }

    /// The contexts in this Mac's kubeconfig that another device can use. Nil if the kubeconfig
    /// didn't load, because an empty list would remove this Mac's contexts from iCloud Keychain.
    var contextsToSync: [SyncedContext]? {
        guard !kubeconfigs.isEmpty else { return nil }
        let candidates = kubeconfigs.flatMap { (try? $0.inliningCertificates().importCandidates()) ?? [] }
        return candidates.compactMap(\.stored).map {
            SyncedContext(mac: thisMac, context: $0, isReadOnly: settings.isReadOnly($0.name))
        }
    }

    private func syncContexts() {
        guard syncStore != nil, settings.syncsContexts, let contextsToSync else { return }
        do {
            try applySync(wanted: contextsToSync)
            syncProblem = nil
        } catch {
            syncProblem = error.localizedDescription
        }
    }

    private func applySync(wanted: [SyncedContext]) throws {
        guard let syncStore else { return }
        let changes = SyncChanges(stored: try syncStore.contexts(), wanted: wanted, mac: thisMac)
        for context in changes.save { try syncStore.save(context) }
        for context in changes.remove { try syncStore.remove(context) }
    }

    /// Syncs the contexts each time the user marks one read-only or removes the mark.
    private func syncReadOnlyChanges() {
        let settings = settings
        let changes = Observations { settings.readOnlyContexts }
        readOnlyWatch = Task { [weak self] in
            for await _ in changes { self?.syncContexts() }
        }
    }

    /// Whether this context came from a Mac. The user can't remove a synced context on this device.
    public func isSynced(_ context: String) -> Bool {
        device?.synced.contains { $0.context.name == context } ?? false
    }

    /// Reads the Keychain of an iPhone or iPad again and returns the names of the contexts that
    /// changed since the last reload. Returns nil on the Mac, with demo data, or if the Keychain
    /// can't be read.
    public func changedContexts() -> Set<String>? {
        guard case .device(let load) = source, let latest = try? load() else { return nil }
        return latest.changes(since: device)
    }

    // MARK: - Connecting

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
            opened = try await LiveCluster(kubeconfig: kubeconfig(for: context), context: context, signIns: signIns)
        }
        // Another window opened the same context while this one waited.
        if let cluster = clusters[context.name] {
            await opened.shutdown()
            return cluster
        }
        clusters[context.name] = opened
        return opened
    }

    /// Signs in to the context's OIDC provider. `openPage` shows the provider's page until it redirects
    /// to a URL with the given scheme, and returns that URL.
    public func signIn(to context: ContextInfo, openPage: @MainActor (_ page: URL, _ scheme: String) async throws -> URL) async throws {
        try await kubeconfig(for: context).signIn(context: context.name, signIns: signIns, openPage: openPage)
    }

    /// Returns the kubeconfig that contains the context. This compares names instead of whole contexts,
    /// because a reload can change a context's namespace while a window still has the old value.
    private func kubeconfig(for context: ContextInfo) throws -> Kubeconfig {
        guard let kubeconfig = kubeconfigs.first(where: { $0.contexts.contains { $0.name == context.name } }) else {
            throw KubeconfigError.unusableContext(context.name)
        }
        return kubeconfig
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
