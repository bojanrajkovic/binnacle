import Foundation
import Synchronization
import Testing
@testable import KubeKit

/// Signs in to Dex with Binnacle's own OIDC code, as the iPhone and iPad app does, instead of with
/// kubelogin.
@Suite(.enabled(if: KindCluster.isAvailable))
struct SignInTests {
    /// Imports a context as the iPhone and iPad app does, and returns the imported kubeconfig and its
    /// provider settings.
    private func imported(_ context: String) throws -> (kubeconfig: Kubeconfig, settings: OIDCSettings) {
        let candidates = try KindCluster.kubeconfig().inliningCertificates().importCandidates()
        let kubeconfig = try Kubeconfig(try #require(candidates.first { $0.id == context }?.stored))
        let arguments = try #require(kubeconfig.plugin(context: context)).arguments
        return (kubeconfig, try #require(try OIDCSettings(arguments: arguments)))
    }

    @Test(.timeLimit(.minutes(4))) func aClientKeepsWorkingAfterItsFirstTokenExpires() async throws {
        let (kubeconfig, settings) = try imported("oidc-service")
        let credentials = Credentials(provider: OIDCProvider(settings: settings), signIns: .memory())
        try await KindCluster.with("oidc-service", in: kubeconfig, credentials: credentials) { cluster in
            try await useForLongerThanACredentialLasts(cluster)
        }
    }

    /// Fills in Dex's sign-in form without a browser. The credentials then refresh the token when it
    /// expires.
    @Test(.timeLimit(.minutes(4))) func aUserKeepsWorkingAfterTheFirstTokenExpires() async throws {
        var kubeconfig = try imported("oidc-service").kubeconfig
        kubeconfig.merged.users?[0].authInfo.exec?.args = try browserArguments()
        let signIns = SignInStore.memory()
        let settings = try #require(try kubeconfig.oidcSettings(context: "oidc-service"))
        let credentials = Credentials(provider: OIDCProvider(settings: settings), signIns: signIns)
        await #expect(throws: SignInRequired.notSignedIn) { try await credentials.current() }

        try await kubeconfig.signIn(context: "oidc-service", signIns: signIns) { page, _ in
            try await DexForm().submit(page, email: "admin@binnacle.test", password: "binnacle")
        }
        let first = try #require(try signIns.signIn(for: settings))
        #expect(first.refreshToken != nil)

        try await KindCluster.with("oidc-service", in: kubeconfig, credentials: credentials) { cluster in
            // Only the admin can list secrets, so this checks who signed in.
            _ = try await cluster.table(try await KindCluster.type("secrets", in: cluster), namespace: "dex", labelSelector: nil, fieldSelector: nil)
            try await useForLongerThanACredentialLasts(cluster)
        }
        #expect(try signIns.signIn(for: settings)?.refreshToken != first.refreshToken)
    }

    @Test func aRejectedRefreshTokenRequiresANewSignIn() async throws {
        let settings = try #require(try OIDCSettings(arguments: browserArguments()))
        let signIns = SignInStore.memory()
        try signIns.save(SignIn(token: "expired", expiry: .distantPast, refreshToken: "invented"), for: settings)
        let credentials = Credentials(provider: OIDCProvider(settings: settings), signIns: signIns)
        // The second request throws the same error, even though the first one removed the refresh
        // token.
        for _ in 1...2 { await #expect(throws: SignInRequired.expired) { try await credentials.current() } }
        #expect(try signIns.signIn(for: settings)?.refreshToken == nil)
    }

    /// Returns the `oidc-admin` user's arguments without the password grant's flags, which selects the
    /// browser grant.
    private func browserArguments() throws -> [String] {
        let arguments = try #require(try KindCluster.kubeconfig().inliningCertificates().plugin(context: "oidc-admin")).arguments
        return arguments.filter { !$0.hasPrefix("--username") && !$0.hasPrefix("--password") && !$0.hasPrefix("--grant-type") }
    }

    @Test func aWrongClientSecretIsRejected() async throws {
        var arguments = try #require(try imported("oidc-service").kubeconfig.plugin(context: "oidc-service")).arguments
        arguments.append("--oidc-client-secret=wrong")
        let provider = OIDCProvider(settings: try #require(try OIDCSettings(arguments: arguments)))
        let error = await #expect(throws: OIDCError.self) { try await provider.signInAsClient() }
        guard case .refused(let host, let code, _) = error else { Issue.record("expected OIDCError.refused, got \(String(describing: error))"); return }
        #expect(host == "localhost")
        #expect(code == "invalid_client")
    }

    @Test func signInFailsWhenTheProvidersCertificateIsUntrusted() async throws {
        let arguments = try #require(try KindCluster.kubeconfig().plugin(context: "oidc-service")).arguments
            .filter { !$0.hasPrefix("--certificate-authority") }
            // Dex's certificate is also valid for 127.0.0.1. This test uses that address because the other
            // tests make the shared session trust the test CA for localhost.
            .map { $0.replacingOccurrences(of: "https://localhost:", with: "https://127.0.0.1:") }
        let provider = OIDCProvider(settings: try #require(try OIDCSettings(arguments: arguments)))
        let error = await #expect(throws: OIDCError.self) { try await provider.signInAsClient() }
        guard case .failed = error else { Issue.record("expected OIDCError.failed, got \(String(describing: error))"); return }
    }
}

/// Submits Dex's sign-in form, and follows its redirects up to the one with Binnacle's own scheme.
private final class DexForm: NSObject, URLSessionTaskDelegate, Sendable {
    private let final = Mutex<URL?>(nil)

    func submit(_ page: URL, email: String, password: String) async throws -> URL {
        let session = URLSession(configuration: .ephemeral, delegate: self, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (html, response) = try await session.data(from: page)
        #expect(String(decoding: html, as: UTF8.self).contains("name=\"password\""))
        var request = URLRequest(url: try #require(response.url))
        request.httpMethod = "POST"
        request.httpBody = Data("login=\(email)&password=\(password)".utf8)
        _ = try await session.data(for: request)
        return try #require(final.withLock { $0 })
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest
    ) async -> URLRequest? {
        guard let url = request.url, url.scheme == RedirectListener.scheme else { return request }
        final.withLock { $0 = url }
        return nil
    }

    /// Accepts any certificate, because the system doesn't trust the test CA that issued Dex's
    /// certificate.
    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge) async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        ServerTrust(anchors: nil, skipsVerification: true).answer(challenge)
    }
}

extension SignInStore {
    /// Keeps sign-ins in memory, because a test process can't use the Keychain.
    static func memory() -> SignInStore {
        let documents = Memory()
        return SignInStore(
            read: { name in documents.values.withLock { $0[name] } },
            write: { document, name in documents.values.withLock { $0[name] = document } },
            remove: { name in documents.values.withLock { $0[name] = nil } },
            names: { documents.values.withLock { Array($0.keys) } })
    }

    private final class Memory: Sendable { let values = Mutex<[String: Data]>([:]) }
}
