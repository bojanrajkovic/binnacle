import Foundation
import Testing
@testable import KubeKit

/// Checks the connection settings that Binnacle builds from a context.
@Suite struct ConnectionTests {
    /// Builds the settings for a kubeconfig that has one context, `lab`, with the given cluster and
    /// user fields.
    private func settings(cluster: String = "", user: String = "token: invented", credentials: Credentials? = nil) throws -> ConnectionSettings {
        try Kubeconfig(documents: ["""
            clusters: [{name: lab, cluster: {server: "https://lab.example"\(cluster)}}]
            users: [{name: alice, user: {\(user)}}]
            contexts: [{name: lab, context: {cluster: lab, user: alice}}]
            """]).connection(context: "lab", credentials: credentials)
    }

    /// Returns the `Authorization` header of a request that uses `settings`.
    private func header(_ settings: ConnectionSettings) async throws -> String? {
        let transport = Transport(settings)
        defer { transport.invalidate() }
        return try await transport.request(path: "/version").value(forHTTPHeaderField: "Authorization")
    }

    private func path(_ name: String) throws -> String {
        try #require(Bundle.module.url(forResource: name, withExtension: "pem", subdirectory: "Fixtures")).path
    }

    private func inline(_ name: String) throws -> String {
        try Data(contentsOf: URL(fileURLWithPath: path(name))).base64EncodedString()
    }

    @Test(arguments: [
        ("token: invented", "Bearer invented"),
        ("username: alice, password: invented", "Basic YWxpY2U6aW52ZW50ZWQ="),
        ("token: invented, tokenFile: /nonexistent", "Bearer invented"),
        ("token: invented, username: \"\", password: \"\"", "Bearer invented"),
    ])
    func sendsTheUsersCredentials(user: String, expected: String) async throws {
        #expect(try await header(settings(user: user)) == expected)
    }

    @Test func readsATokenFileForEachRequest() async throws {
        let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let settings = try settings(user: "token: old, tokenFile: \"\(file.path)\"")
        for token in ["first", "second"] {
            try Data("\(token)\n".utf8).write(to: file)
            #expect(try await header(settings) == "Bearer \(token)")
        }
    }

    @Test func aPluginsCredentialReplacesTheUsersToken() async throws {
        let user = "token: old, exec: {apiVersion: client.authentication.k8s.io/v1, command: invented}"
        let credentials = Credentials { _ in Credential(secret: .token("new"), expiry: nil) }
        #expect(try await header(settings(user: user, credentials: credentials)) == "Bearer new")
        #expect(throws: KubeconfigError.unusableContext("lab")) { try settings(user: user) }
    }

    @Test func readsACertificateAndKeyFromFilesOrInlineData() throws {
        let name = "keys/rsa-pkcs8"
        for user in [
            "client-certificate: \"\(try path(name))\", client-key: \"\(try path(name))\"",
            "client-certificate-data: \(try inline(name)), client-key: \"\(try path(name))\"",
            "client-certificate: /nonexistent, client-certificate-data: \(try inline(name)), client-key-data: \(try inline(name))",
        ] {
            guard case .certificate(let identity) = try settings(user: user).authentication else {
                Issue.record("expected a client certificate for \(user.prefix(60))")
                continue
            }
            #expect(identity.credential.identity != nil)
        }
    }

    @Test(arguments: ["", "tokenFile: \"\"", "client-certificate-data: aW52ZW50ZWQ=", "username: alice", "token: \"\""])
    func aUserWithIncompleteCredentialsIsUnusable(user: String) {
        #expect(throws: KubeconfigError.unusableContext("lab")) { try settings(user: user) }
    }

    @Test func readsTheCertificateAuthorityFromAFileOrInlineData() throws {
        let file = try path("client-cert")
        for cluster in [
            ", certificate-authority: \"\(file)\"",
            ", certificate-authority: \"\(file)\", certificate-authority-data: \"\"",
            ", certificate-authority: /nonexistent, certificate-authority-data: \(try inline("client-cert"))",
        ] {
            #expect(try settings(cluster: cluster).trust.anchors?.count == 1)
        }
        #expect(try settings().trust.anchors == nil)
    }

    /// Loads two kubeconfigs from different folders. Each folder also contains the certificate
    /// authority file that its kubeconfig references.
    @Test func resolvesRelativePathsAgainstTheKubeconfigsFolder() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        for name in ["east", "west"] {
            let folder = root.appending(path: name)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try FileManager.default.copyItem(atPath: path("client-cert"), toPath: folder.appending(path: "\(name).crt").path)
            try Data("""
                clusters: [{name: \(name), cluster: {server: "https://\(name).example", certificate-authority: \(name).crt}}]
                users: [{name: \(name), user: {tokenFile: secrets/token, client-certificate: ../a.pem, client-key: /certs/a.key}}]
                contexts: [{name: \(name), context: {cluster: \(name), user: \(name)}}]
                """.utf8).write(to: folder.appending(path: "config"))
        }
        let list = ["east", "west"].map { root.appending(path: "\($0)/config").path }.joined(separator: ":")
        let kubeconfig = try Kubeconfig.load(environment: ["KUBECONFIG": list], home: root)
        for name in ["east", "west"] {
            let settings = try kubeconfig.connection(context: name)
            #expect(settings.trust.anchors?.count == 1)
            guard case .tokenFile(let path, _) = settings.authentication else {
                Issue.record("expected a token file")
                continue
            }
            #expect(path == root.appending(path: "\(name)/secrets/token").path)
        }
        #expect(kubeconfig.merged.users.first?.user.clientCertificate == root.appending(path: "a.pem").path)
        #expect(kubeconfig.merged.users.first?.user.clientKey == "/certs/a.key")
    }

    @Test(arguments: [("./bin/plugin", "/kube/bin/plugin"), ("bin/plugin", "/kube/bin/plugin"), ("kubelogin", "kubelogin"), ("/opt/plugin", "/opt/plugin")])
    func resolvesAPluginCommandThatIsAPath(command: String, expected: String) throws {
        let file = try KubeconfigFile(yaml: "users: [{name: a, user: {exec: {apiVersion: v1, command: \(command)}}}]")
        #expect(file.resolvingPaths(against: URL(fileURLWithPath: "/kube")).users.first?.user.exec?.command == expected)
    }

    @Test func leavesAnEmptyPathEmpty() throws {
        let file = try KubeconfigFile(yaml: "clusters: [{name: a, cluster: {server: \"https://a.example\", certificate-authority: \"\"}}]")
        #expect(file.resolvingPaths(against: URL(fileURLWithPath: "/kube")).clusters.first?.cluster.authority == nil)
    }

    @Test func aCertificateAuthorityThatCannotBeReadIsAnError() {
        #expect(throws: KubeconfigError.invalidAuthority("lab")) { try settings(cluster: ", certificate-authority-data: aW52ZW50ZWQ=") }
        #expect(throws: KubeconfigError.unreadableFile("/nonexistent")) { try settings(cluster: ", certificate-authority: /nonexistent") }
    }

    @Test(arguments: [("", false), (", insecure-skip-tls-verify: false", false), (", insecure-skip-tls-verify: true", true)])
    func onlyTheKubeconfigCanTurnOffCertificateChecks(setting: String, skips: Bool) throws {
        #expect(try settings(cluster: setting).trust.skipsVerification == skips)
    }

    /// Binnacle 0.2.0 wrote these files with swiftkube. They include fields that `KubeconfigFile`
    /// ignores.
    @Test func readsTheContextsThatVersion020Stored() throws {
        func stored(_ name: String) throws -> Kubeconfig {
            try Kubeconfig(StoredContext(name: name, document: fixture("stored-0.2.0-\(name)")))
        }
        let certificate = try stored("certificate")
        #expect(certificate.contexts == [ContextInfo(name: "certificate", cluster: "lab", user: "alice", namespace: "web")])
        #expect(certificate.current == "certificate")
        let settings = try certificate.connection(context: "certificate")
        #expect(settings.server.absoluteString == "https://lab.example:6443")
        #expect(settings.trust.anchors?.count == 1)
        #expect(!settings.trust.skipsVerification)
        guard case .certificate = settings.authentication else {
            Issue.record("expected a client certificate")
            return
        }

        let kubelogin = try stored("kubelogin")
        #expect(kubelogin.plugin(context: "kubelogin")?.environment == ["LAB": "1"])
        #expect(try kubelogin.oidcSettings(context: "kubelogin") != nil)
        #expect(try kubelogin.importCandidates().first?.problem == nil)
    }

    @Test(arguments: ["{clusters: null, contexts: null, users: null, current-context: \"\"}", "", "# only a comment\n", "---\n"])
    func readsAKubeconfigWithNoContexts(document: String) throws {
        #expect(try Kubeconfig(documents: [document]).contexts.isEmpty)
    }

    @Test func rejectsADocumentThatIsNotAKubeconfig() {
        #expect(throws: (any Error).self) { try Kubeconfig(documents: ["just some text"]) }
    }
}
