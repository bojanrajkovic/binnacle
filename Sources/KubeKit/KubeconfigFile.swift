import Foundation
import Yams

/// A kubeconfig document. It has only the fields that Binnacle reads, so Binnacle writes only those
/// fields when it saves a copy.
struct KubeconfigFile: Codable, Sendable {
    private(set) var apiVersion = "v1"
    private(set) var kind = "Config"
    var clusters: [NamedCluster] = []
    var users: [NamedUser] = []
    var contexts: [NamedContext] = []
    var currentContext: String?

    struct NamedCluster: Codable, Sendable {
        let name: String
        var cluster: Cluster
    }

    struct NamedUser: Codable, Sendable {
        let name: String
        var user: User
    }

    struct NamedContext: Codable, Sendable {
        let name: String
        let context: Context
    }

    struct Context: Codable, Sendable {
        let cluster: String
        let user: String
        let namespace: String?
    }

    struct Cluster: Codable, Sendable {
        let server: String
        let insecureSkipTLSVerify: Bool?
        var certificateAuthority: String?
        var certificateAuthorityData: Data?

        var authority: Source? { Source(data: certificateAuthorityData, path: certificateAuthority) }

        enum CodingKeys: String, CodingKey {
            case server
            case insecureSkipTLSVerify = "insecure-skip-tls-verify"
            case certificateAuthority = "certificate-authority"
            case certificateAuthorityData = "certificate-authority-data"
        }
    }

    struct User: Codable, Sendable {
        var clientCertificate: String?
        var clientCertificateData: Data?
        var clientKey: String?
        var clientKeyData: Data?
        let token: String?
        var tokenFile: String?
        let username: String?
        let password: String?
        let authProvider: AuthProvider?
        var exec: Exec?

        var certificate: Source? { Source(data: clientCertificateData, path: clientCertificate) }
        var key: Source? { Source(data: clientKeyData, path: clientKey) }

        enum CodingKeys: String, CodingKey {
            case clientCertificate = "client-certificate"
            case clientCertificateData = "client-certificate-data"
            case clientKey = "client-key"
            case clientKeyData = "client-key-data"
            case token, tokenFile, username, password
            case authProvider = "auth-provider"
            case exec
        }
    }

    struct AuthProvider: Codable, Sendable {
        let name: String
    }

    struct Exec: Codable, Sendable {
        var command: String
        var args: [String]?
        let env: [Variable]?
        let apiVersion: String
        let installHint: String?
    }

    struct Variable: Codable, Sendable {
        let name: String
        let value: String
    }

    /// The location of a certificate or key, which is either inline in the kubeconfig or in a file.
    /// As in kubectl, inline data takes precedence over a file, and an empty value counts as
    /// missing.
    enum Source {
        case inline(Data)
        case file(String)

        init?(data: Data?, path: String?) {
            if let data, !data.isEmpty {
                self = .inline(data)
            } else if let path, !path.isEmpty {
                self = .file(path)
            } else {
                return nil
            }
        }

        /// The file's path, or nil when the data is inline.
        var path: String? {
            if case .file(let path) = self { path } else { nil }
        }

        func contents() throws -> Data {
            switch self {
            case .inline(let data):
                return data
            case .file(let path):
                guard let data = FileManager.default.contents(atPath: path) else { throw KubeconfigError.unreadableFile(path) }
                return data
            }
        }
    }

    enum CodingKeys: String, CodingKey {
        case apiVersion, kind, clusters, users, contexts
        case currentContext = "current-context"
    }

    init() {}

    /// Decodes a YAML document. An empty document produces a kubeconfig with no contexts.
    init(yaml: String) throws {
        self.init()
        if let root = try Yams.compose(yaml: yaml) { self = try YAMLDecoder().decode(Self?.self, from: root) ?? self }
    }

    /// Decodes a missing or `null` list as an empty list, because `kubectl config` writes `null`
    /// for an empty list.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        clusters = try container.decodeIfPresent([NamedCluster].self, forKey: .clusters) ?? []
        users = try container.decodeIfPresent([NamedUser].self, forKey: .users) ?? []
        contexts = try container.decodeIfPresent([NamedContext].self, forKey: .contexts) ?? []
        currentContext = try container.decodeIfPresent(String.self, forKey: .currentContext)
    }

    /// Returns a copy of the kubeconfig with its relative paths resolved against `folder`, as in
    /// kubectl. `folder` is the folder that contains the kubeconfig. A plugin command without a
    /// slash isn't changed, because Binnacle searches `PATH` for it.
    func resolvingPaths(against folder: URL) -> KubeconfigFile {
        func absolute(_ path: String) -> String {
            guard !path.isEmpty, !path.hasPrefix("/") else { return path }
            return folder.appending(path: path).standardizedFileURL.path
        }
        var copy = self
        for index in clusters.indices {
            copy.clusters[index].cluster.certificateAuthority = clusters[index].cluster.certificateAuthority.map(absolute)
        }
        for index in users.indices {
            let user = users[index].user
            copy.users[index].user.clientCertificate = user.clientCertificate.map(absolute)
            copy.users[index].user.clientKey = user.clientKey.map(absolute)
            copy.users[index].user.tokenFile = user.tokenFile.map(absolute)
            if let command = user.exec?.command, command.contains("/") { copy.users[index].user.exec?.command = absolute(command) }
        }
        return copy
    }
}
