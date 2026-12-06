import Foundation
import SwiftkubeClient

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
    private let merged: KubeConfig

    /// Parses kubeconfig documents and merges them the way kubectl does: for a name that appears
    /// in more than one file, the first file wins.
    public init(documents: [String]) throws {
        var merged = try KubeConfig.from(config: "apiVersion: v1\nkind: Config\n")
        for document in documents {
            let next = try KubeConfig.from(config: document)
            let knownClusters = Set((merged.clusters ?? []).map(\.name))
            let knownUsers = Set((merged.users ?? []).map(\.name))
            let knownContexts = Set((merged.contexts ?? []).map(\.name))
            merged.clusters = (merged.clusters ?? []) + (next.clusters ?? []).filter { !knownClusters.contains($0.name) }
            merged.users = (merged.users ?? []) + (next.users ?? []).filter { !knownUsers.contains($0.name) }
            merged.contexts = (merged.contexts ?? []) + (next.contexts ?? []).filter { !knownContexts.contains($0.name) }
            merged.currentContext = merged.currentContext ?? next.currentContext
        }
        self.merged = merged
        current = merged.currentContext
        contexts = (merged.contexts ?? []).map {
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

    /// Loads the user's kubeconfig. A listed file that doesn't exist is skipped, as kubectl skips it.
    /// Throws ``KubeconfigError/noFiles(_:)`` when none of them exists.
    public static func load(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) throws -> Kubeconfig {
        let paths = paths(environment: environment, home: home)
        let documents = paths.compactMap { try? String(contentsOf: $0, encoding: .utf8) }
        guard !documents.isEmpty else { throw KubeconfigError.noFiles(paths.map(\.path)) }
        return try Kubeconfig(documents: documents)
    }

    /// The connection settings for a context. This runs the context's exec plugin when it has one,
    /// so call it off the main actor.
    func clientConfig(context: String) throws -> KubernetesClientConfig {
        guard let config = try KubernetesClientConfig.from(kubeConfig: merged, contextName: context, logger: nil) else {
            throw KubeconfigError.unusableContext(context)
        }
        return config
    }
}

public enum KubeconfigError: Error, LocalizedError, Equatable {
    case noFiles([String])
    case unusableContext(String)

    public var errorDescription: String? {
        switch self {
        case .noFiles(let paths):
            "No kubeconfig found. Binnacle looked for \(paths.joined(separator: ", "))."
        case .unusableContext(let name):
            "Context \(name) can't be used. Its cluster, user, or credentials are missing from the kubeconfig, or its exec plugin failed."
        }
    }
}
