import Foundation

/// A context that the app stores in the Keychain. Its document is a kubeconfig that contains only
/// that context, its cluster, and its user. The document includes credentials.
public struct StoredContext: Codable, Sendable, Equatable {
    public let name: String
    public let document: Data

    public init(name: String, document: Data) {
        self.name = name
        self.document = document
    }
}

/// Why the iPhone app can't use a context from an imported kubeconfig.
public enum ImportProblem: Error, LocalizedError, Equatable {
    /// The user signs in with this credential plugin, and an iOS app can't start another program.
    case plugin(String)
    /// The user signs in through kubelogin with this OIDC grant, which Binnacle doesn't support.
    case grant(String)
    /// A credential or certificate is in this file, which isn't part of the kubeconfig.
    case file(String)
    /// A setting in kubelogin's arguments is missing or malformed.
    case invalidSettings
    /// The kubeconfig has no entry for the context's cluster or user.
    case incomplete

    public var errorDescription: String? {
        switch self {
        case .plugin(let name): "It signs in with \(name), which can't run on this device."
        case .grant(let name): "It signs in with kubelogin's \(name) grant, which Binnacle doesn't support on this device."
        case .file(let path): "It needs the file \(path), which isn't part of the kubeconfig."
        case .invalidSettings: "Its kubelogin settings have a missing or invalid value."
        case .incomplete: "Its cluster or user is missing from the kubeconfig."
        }
    }
}

/// A context in an imported kubeconfig, with either what to store or why it can't be used.
public struct ImportCandidate: Identifiable, Sendable, Equatable {
    public let context: ContextInfo
    public let result: Result<StoredContext, ImportProblem>

    public var id: String { context.id }
    public var stored: StoredContext? { try? result.get() }
    public var problem: ImportProblem? {
        if case .failure(let problem) = result { problem } else { nil }
    }
}

extension Kubeconfig {
    /// Loads a context that `importCandidates()` split off.
    public init(_ stored: StoredContext) throws {
        try self.init(documents: [String(decoding: stored.document, as: UTF8.self)])
    }

    /// Splits the kubeconfig into one candidate per context.
    ///
    /// Each context gets its own document, because separate kubeconfigs often use the same name for
    /// different users. kubeadm names every cluster's admin `kubernetes-admin`, for example.
    public func importCandidates() throws -> [ImportCandidate] {
        try contexts.map { ImportCandidate(context: $0, result: try split($0)) }
    }

    /// Returns a copy that includes the contents of the kubeconfig's certificate and key files, so
    /// another device can use it. If a file can't be read, the copy contains only the file's path.
    /// The copy also contains only the path of a token file, because another program usually
    /// replaces the token in it.
    public func inliningCertificates(read: (String) -> Data? = FileManager.default.contents(atPath:)) -> Kubeconfig {
        var copy = self
        for index in merged.clusters.indices {
            if let path = merged.clusters[index].cluster.authority?.path { copy.merged.clusters[index].cluster.certificateAuthorityData = read(path) }
        }
        for index in merged.users.indices {
            let user = merged.users[index].user
            if let path = user.certificate?.path { copy.merged.users[index].user.clientCertificateData = read(path) }
            if let path = user.key?.path { copy.merged.users[index].user.clientKeyData = read(path) }
            if let arguments = user.exec?.args {
                copy.merged.users[index].user.exec?.args = OIDCSettings.inliningCertificates(in: arguments, read: read)
            }
        }
        return copy
    }

    private func split(_ context: ContextInfo) throws -> Result<StoredContext, ImportProblem> {
        guard let entry = merged.contexts.first(where: { $0.name == context.name }),
            let cluster = merged.clusters.first(where: { $0.name == context.cluster }),
            let user = merged.users.first(where: { $0.name == context.user })
        else { return .failure(.incomplete) }
        if let problem = Self.problem(cluster: cluster.cluster, user: user.user) { return .failure(problem) }

        var config = KubeconfigFile()
        config.clusters = [cluster]
        config.users = [user]
        config.contexts = [entry]
        config.currentContext = context.name
        // Every JSON document is also YAML, so the kubeconfig parser reads this back.
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return .success(StoredContext(name: context.name, document: try encoder.encode(config)))
    }

    private static func problem(cluster: KubeconfigFile.Cluster, user: KubeconfigFile.User) -> ImportProblem? {
        if let exec = user.exec {
            do {
                guard try OIDCSettings(arguments: exec.args ?? []) != nil else {
                    return .plugin(URL(fileURLWithPath: exec.command).lastPathComponent)
                }
            } catch {
                return error
            }
        }
        if let provider = user.authProvider { return .plugin(provider.name) }
        let tokenFile = user.token?.isEmpty == false ? nil : user.tokenFile
        let files = [cluster.authority?.path, user.certificate?.path, user.key?.path, tokenFile]
        return files.compactMap(\.self).first.map(ImportProblem.file)
    }
}
