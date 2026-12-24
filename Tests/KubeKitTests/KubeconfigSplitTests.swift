import Foundation
import Testing
@testable import KubeKit

@Suite struct KubeconfigSplitTests {
    /// Splits a kubeconfig that has one context, `lab`, with the given cluster and user fields.
    private func split(cluster: String = "", user: String) throws -> ImportCandidate {
        let candidates = try Kubeconfig(documents: ["""
            apiVersion: v1
            kind: Config
            clusters: [{name: lab, cluster: {server: "https://lab.example"\(cluster)}}]
            users: [{name: alice, user: {\(user)}}]
            contexts: [{name: lab, context: {cluster: lab, user: alice}}]
            """]).importCandidates()
        return try #require(candidates.first)
    }

    @Test func aStoredContextLoadsOnItsOwn() throws {
        let certificate = Data("invented".utf8).base64EncodedString()
        let candidate = try split(
            cluster: ", certificate-authority-data: \(certificate)", user: "client-certificate-data: \(certificate), client-key-data: \(certificate)")
        let stored = try #require(candidate.stored)
        let loaded = try Kubeconfig(stored)
        #expect(stored.name == "lab")
        #expect(loaded.contexts == [candidate.context])
        #expect(loaded.current == "lab")
        #expect(try loaded.importCandidates() == [candidate])
    }

    @Test func contextsWithTheSameUserNameKeepTheirOwnCredentials() throws {
        let stored = try ["east", "west"].map { name in
            try #require(try Kubeconfig(documents: ["""
                apiVersion: v1
                kind: Config
                clusters: [{name: kubernetes, cluster: {server: "https://\(name).example"}}]
                users: [{name: kubernetes-admin, user: {token: invented-\(name)}}]
                contexts: [{name: \(name), context: {cluster: kubernetes, user: kubernetes-admin}}]
                """]).importCandidates().first?.stored)
        }
        for (context, name) in zip(stored, ["east", "west"]) {
            let text = String(decoding: context.document, as: UTF8.self)
            #expect(text.contains("invented-\(name)"))
            #expect(text.contains("https://\(name).example"))
            #expect(try Kubeconfig(context).clientConfig(context: name).masterURL.host() == "\(name).example")
        }
    }

    @Test func aStoredContextLeavesOutTheOtherContexts() throws {
        let candidates = try Kubeconfig(documents: ["""
            apiVersion: v1
            kind: Config
            clusters: [{name: a, cluster: {server: "https://a.example"}}, {name: b, cluster: {server: "https://b.example"}}]
            users: [{name: a, user: {token: invented-a}}, {name: b, user: {token: invented-b}}]
            contexts: [{name: a, context: {cluster: a, user: a}}, {name: b, context: {cluster: b, user: b}}]
            """]).importCandidates()
        let first = try #require(candidates.first?.stored)
        #expect(!String(decoding: first.document, as: UTF8.self).contains("invented-b"))
    }

    @Test(arguments: [
        ("exec: {apiVersion: client.authentication.k8s.io/v1, command: /opt/bin/kubelogin}", ImportProblem.plugin("kubelogin")),
        ("auth-provider: {name: gcp, config: {}}", .plugin("gcp")),
        ("client-certificate: /certs/a.pem, client-key-data: aW52ZW50ZWQ=", .file("/certs/a.pem")),
        ("client-certificate-data: aW52ZW50ZWQ=, client-key: /certs/a.key", .file("/certs/a.key")),
        ("token-file: /run/token", .file("/run/token")),
    ])
    func aUserThatNeedsTheMacIsUnsupported(user: String, problem: ImportProblem) throws {
        #expect(try split(user: user).problem == problem)
    }

    @Test func aCertificateAuthorityFileIsUnsupported() throws {
        #expect(try split(cluster: ", certificate-authority: /certs/ca.pem", user: "token: invented").problem == .file("/certs/ca.pem"))
    }

    /// Kubernetes uses the inline value when a kubeconfig has both.
    @Test func anInlineValueWinsOverAFile() throws {
        let candidate = try split(
            cluster: ", certificate-authority: /certs/ca.pem, certificate-authority-data: aW52ZW50ZWQ=", user: "token: invented, token-file: /run/token")
        #expect(candidate.problem == nil)
    }

    @Test func certificateFilesAreCopiedIntoTheContext() throws {
        let kubeconfig = try Kubeconfig(documents: ["""
            apiVersion: v1
            kind: Config
            clusters: [{name: lab, cluster: {server: "https://lab.example", certificate-authority: /certs/ca.pem}}]
            users: [{name: alice, user: {client-certificate: /certs/a.pem, client-key: /certs/a.key}}, {name: bob, user: {client-certificate: /certs/gone.pem}}]
            contexts: [{name: lab, context: {cluster: lab, user: alice}}, {name: gone, context: {cluster: lab, user: bob}}]
            """])
        let candidates = try kubeconfig.inliningCertificates { $0.contains("gone") ? nil : Data("contents of \($0)".utf8) }.importCandidates()
        let loaded = try Kubeconfig(try #require(candidates.first?.stored))
        #expect(loaded.merged.clusters?.first?.cluster.certificateAuthorityData == Data("contents of /certs/ca.pem".utf8))
        #expect(loaded.merged.users?.first?.authInfo.clientCertificateData == Data("contents of /certs/a.pem".utf8))
        #expect(loaded.merged.users?.first?.authInfo.clientKeyData == Data("contents of /certs/a.key".utf8))
        #expect(candidates.last?.problem == .file("/certs/gone.pem"))
    }

    @Test func aKubeloginContextIsStoredWithItsProvidersCertificate() throws {
        let candidates = try Kubeconfig(documents: ["""
            apiVersion: v1
            kind: Config
            clusters: [{name: lab, cluster: {server: "https://lab.example"}}]
            users:
              - name: robot
                user:
                  exec:
                    apiVersion: client.authentication.k8s.io/v1
                    command: kubectl
                    args: [oidc-login, get-token, "--oidc-issuer-url=https://id.example", --oidc-client-id=lab, --oidc-client-secret=invented,
                      --grant-type=client-credentials, --certificate-authority=/certs/id.pem]
            contexts: [{name: lab, context: {cluster: lab, user: robot}}]
            """]).inliningCertificates { $0 == "/certs/id.pem" ? try? fixture("client-cert", extension: "pem") : nil }.importCandidates()
        let loaded = try Kubeconfig(try #require(candidates.first?.stored))
        let settings = try OIDCSettings(arguments: try #require(loaded.plugin(context: "lab")).arguments)
        #expect(settings?.certificateAuthorities?.count == 1)
    }

    @Test func aContextWithoutItsUserIsIncomplete() throws {
        let candidates = try Kubeconfig(documents: ["""
            apiVersion: v1
            kind: Config
            clusters: [{name: lab, cluster: {server: "https://lab.example"}}]
            contexts: [{name: lab, context: {cluster: lab, user: missing}}]
            """]).importCandidates()
        #expect(candidates.first?.problem == .incomplete)
    }
}
