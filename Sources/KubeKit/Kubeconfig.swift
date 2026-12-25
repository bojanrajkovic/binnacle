import Foundation

/// One context from a kubeconfig: a cluster, a user, and a default namespace.
public struct ContextInfo: Identifiable, Hashable, Sendable {
    public let name: String
    public let cluster: String
    public let user: String
    /// The namespace the context selects. Nil means the kubeconfig names none.
    public let namespace: String?

    public var id: String { name }

    public init(name: String, cluster: String, user: String, namespace: String?) {
        self.name = name
        self.cluster = cluster
        self.user = user
        self.namespace = namespace
    }
}

/// The contexts the user's kubeconfig files define.
public struct Kubeconfig: Sendable {
    public let contexts: [ContextInfo]
    /// The `current-context` of the first file that sets one.
    public let current: String?
    var merged: KubeconfigFile

    /// Parses kubeconfig documents and merges them the way kubectl does: for a name that appears
    /// in more than one file, the first file wins.
    public init(documents: [String]) throws {
        self.init(files: try documents.map(KubeconfigFile.init(yaml:)))
    }

    private init(files: [KubeconfigFile]) {
        var merged = KubeconfigFile()
        for next in files {
            let knownClusters = Set(merged.clusters.map(\.name))
            let knownUsers = Set(merged.users.map(\.name))
            let knownContexts = Set(merged.contexts.map(\.name))
            merged.clusters += next.clusters.filter { !knownClusters.contains($0.name) }
            merged.users += next.users.filter { !knownUsers.contains($0.name) }
            merged.contexts += next.contexts.filter { !knownContexts.contains($0.name) }
            merged.currentContext = merged.currentContext ?? next.currentContext
        }
        self.merged = merged
        current = merged.currentContext
        contexts = merged.contexts.map {
            ContextInfo(name: $0.name, cluster: $0.context.cluster, user: $0.context.user, namespace: $0.context.namespace)
        }
    }

    /// The files kubectl would read: each path in `KUBECONFIG`, or `~/.kube/config` when it is unset.
    public static func paths(environment: [String: String], home: URL) -> [URL] {
        if let list = environment["KUBECONFIG"], !list.isEmpty {
            return list.split(separator: ":").map { path in
                path.hasPrefix("~/") ? home.appending(path: String(path.dropFirst(2))) : URL(fileURLWithPath: String(path))
            }
        }
        return [home.appending(path: ".kube/config")]
    }

    #if os(macOS)
    /// Loads the user's kubeconfig. A listed file that doesn't exist is skipped, as kubectl skips it.
    /// Throws ``KubeconfigError/noFiles(_:)`` when none of them exists.
    public static func load(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) throws -> Kubeconfig {
        let paths = paths(environment: environment, home: home)
        let files = try paths.compactMap { path in
            try (try? String(contentsOf: path, encoding: .utf8))
                .map { try KubeconfigFile(yaml: $0).resolvingPaths(against: path.deletingLastPathComponent()) }
        }
        guard !files.isEmpty else { throw KubeconfigError.noFiles(paths.map(\.path)) }
        return Kubeconfig(files: files)
    }
    #endif

    /// Returns the exec plugin that the context's user names, or nil when the user authenticates
    /// another way.
    func plugin(context: String) -> ExecPlugin? {
        entries(context: context)?.user.exec.map(ExecPlugin.init)
    }

    /// Returns the ``Credentials`` for a user with an exec plugin, or nil for a user without a plugin.
    /// On a Mac, ``Credentials`` runs the plugin. An iPhone or iPad can't run plugins, so if the
    /// plugin is kubelogin, ``Credentials`` signs in to the OIDC provider directly.
    func credentials(context: String, signIns: SignInStore) throws -> Credentials? {
        guard let plugin = plugin(context: context) else { return nil }
        #if !os(macOS)
        if let settings = try oidcSettings(context: context) { return Credentials(provider: OIDCProvider(settings: settings), signIns: signIns) }
        #endif
        return Credentials(plugin: plugin)
    }

    /// Builds the connection settings for a context. For a user with an exec plugin, pass the
    /// ``Credentials`` that ``credentials(context:signIns:)`` returned.
    func connection(context: String, credentials: Credentials? = nil) throws -> ConnectionSettings {
        guard let (cluster, user) = entries(context: context), let server = URL(string: cluster.server),
            let authentication = try authentication(user: user, credentials: credentials)
        else { throw KubeconfigError.unusableContext(context) }
        return ConnectionSettings(server: server, authentication: authentication, trust: try trust(cluster: cluster, context: context))
    }

    private func authentication(user: KubeconfigFile.User, credentials: Credentials?) throws -> ConnectionSettings.Authentication? {
        if user.exec != nil { return credentials.map { .credentials($0) } }
        if let username = user.username, !username.isEmpty, let password = user.password { return .basic(username: username, password: password) }
        let token = user.token.flatMap { $0.isEmpty ? nil : $0 }
        if let path = user.tokenFile, !path.isEmpty { return .tokenFile(path, fallback: token) }
        if let token { return .token(token) }
        guard let certificate = user.certificate, let key = user.key else { return nil }
        return .certificate(try Identity(certificate: certificate.contents(), key: key.contents()))
    }

    private func trust(cluster: KubeconfigFile.Cluster, context: String) throws -> ServerTrust {
        if cluster.insecureSkipTLSVerify == true { return ServerTrust(anchors: nil, skipsVerification: true) }
        guard let authority = cluster.authority else { return ServerTrust(anchors: nil, skipsVerification: false) }
        guard let anchors = PEM.certificates(in: try authority.contents()) else { throw KubeconfigError.invalidAuthority(context) }
        return ServerTrust(anchors: anchors, skipsVerification: false)
    }

    /// Returns the cluster and user that a context refers to, or nil when the context, cluster, or
    /// user is missing.
    private func entries(context: String) -> (cluster: KubeconfigFile.Cluster, user: KubeconfigFile.User)? {
        guard let context = merged.contexts.first(where: { $0.name == context })?.context,
            let cluster = merged.clusters.first(where: { $0.name == context.cluster })?.cluster,
            let user = merged.users.first(where: { $0.name == context.user })?.user
        else { return nil }
        return (cluster, user)
    }
}

public enum KubeconfigError: Error, LocalizedError, Equatable {
    case noFiles([String])
    case unusableContext(String)
    /// The certificate authority of this context's cluster isn't valid.
    case invalidAuthority(String)
    /// Binnacle can't read this file, which the kubeconfig refers to.
    case unreadableFile(String)

    public var errorDescription: String? {
        switch self {
        case .noFiles(let paths):
            "No kubeconfig found. Binnacle looked for \(paths.joined(separator: ", "))."
        case .unusableContext(let name):
            "Context \(name) can't be used. Its cluster, user, or credentials are missing from the kubeconfig."
        case .invalidAuthority(let name):
            "Context \(name) can't be used. Its cluster's certificate authority isn't valid PEM."
        case .unreadableFile(let path):
            "Binnacle can't read \(path). The kubeconfig refers to that file."
        }
    }
}
