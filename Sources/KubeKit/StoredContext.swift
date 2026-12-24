import Foundation
import SwiftkubeClient

/// One context as the iPhone app stores it: a kubeconfig that holds only that context, its cluster,
/// and its user. The document contains credentials.
public struct StoredContext: Sendable, Equatable {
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
    /// A credential or certificate is in this file, which isn't part of the kubeconfig.
    case file(String)
    /// The kubeconfig has no entry for the context's cluster or user.
    case incomplete

    public var errorDescription: String? {
        switch self {
        case .plugin(let name): "It signs in with \(name), which can't run on this device."
        case .file(let path): "It needs the file \(path), which isn't part of the kubeconfig."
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

    private func split(_ context: ContextInfo) throws -> Result<StoredContext, ImportProblem> {
        guard let entry = merged.contexts?.first(where: { $0.name == context.name }),
            let cluster = merged.clusters?.first(where: { $0.name == context.cluster }),
            let user = merged.users?.first(where: { $0.name == context.user })
        else { return .failure(.incomplete) }
        if let problem = Self.problem(cluster: cluster.cluster, user: user.authInfo) { return .failure(problem) }

        var config = merged
        config.clusters = [cluster]
        config.users = [user]
        config.contexts = [entry]
        config.currentContext = context.name
        // Every JSON document is also YAML, so the kubeconfig parser reads this back.
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return .success(StoredContext(name: context.name, document: try encoder.encode(config)))
    }

    private static func problem(cluster: Cluster, user: AuthInfo) -> ImportProblem? {
        if let exec = user.exec { return .plugin(URL(fileURLWithPath: exec.command).lastPathComponent) }
        if let provider = user.authProvider { return .plugin(provider.name) }
        // An inline value takes precedence over a file.
        let files = [
            cluster.certificateAuthorityData == nil ? cluster.certificateAuthority : nil,
            user.clientCertificateData == nil ? user.clientCertificate : nil,
            user.clientKeyData == nil ? user.clientKey : nil,
            user.token == nil ? user.tokenFile : nil,
        ]
        return files.compactMap(\.self).first.map(ImportProblem.file)
    }
}
