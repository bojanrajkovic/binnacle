import Foundation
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
        let credentials = Credentials(provider: OIDCProvider(settings: settings))
        try await KindCluster.with("oidc-service", in: kubeconfig, credentials: credentials) { cluster in
            try await useForLongerThanACredentialLasts(cluster)
        }
    }

    @Test func aWrongClientSecretIsRejected() async throws {
        var arguments = try #require(try imported("oidc-service").kubeconfig.plugin(context: "oidc-service")).arguments
        arguments.append("--oidc-client-secret=wrong")
        let provider = OIDCProvider(settings: try #require(try OIDCSettings(arguments: arguments)))
        let error = await #expect(throws: OIDCError.self) { try await provider.signInAsClient() }
        guard case .refused(let host, let reason) = error else { Issue.record("expected OIDCError.refused, got \(String(describing: error))"); return }
        #expect(host == "localhost")
        #expect(reason.contains("invalid_client"))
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
