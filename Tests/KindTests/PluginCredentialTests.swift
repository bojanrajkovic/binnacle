import Foundation
import Testing
@testable import KubeKit

/// Connects through the kubeconfig's exec plugins. `oidc-admin`, `oidc-viewer`, and `oidc-service`
/// use kubelogin, which signs in to Dex. `cert-admin` uses `cert-plugin.sh`. Each plugin issues a credential that
/// expires after two minutes.
@Suite(.enabled(if: KindCluster.isAvailable))
struct PluginCredentialTests {
    @Test(arguments: ["oidc-admin", "oidc-viewer", "oidc-service", "cert-admin"])
    func aPluginUserCanListNamespaces(context: String) async throws {
        let namespaces = try await KindCluster.with(context) { try await $0.namespaces() }
        #expect(namespaces.contains("kube-system"))
    }

    @Test func theViewerCantDeleteADeployment() async throws {
        try await TestNamespace.with { namespace, _ in
            try await KindCluster.with("oidc-viewer") { viewer in
                let error = await #expect(throws: TransportError.self) { try await viewer.delete(namespace.deployment) }
                guard case .status(let code, _)? = error else { return }
                #expect(code == 403)
            }
        }
    }

    /// Sends a request every five seconds for 140 seconds, past the first credential's expiry, then
    /// opens a watch. `Transport` resends an ordinary request after a 401 but doesn't resend a
    /// watch, so the watch succeeds only if the plugin issued a new credential before the old one
    /// expired.
    @Test(.timeLimit(.minutes(4)), arguments: ["oidc-admin", "cert-admin"])
    func requestsKeepWorkingAfterTheFirstCredentialExpires(context: String) async throws {
        try await KindCluster.with(context) { cluster in
            try await useForLongerThanACredentialLasts(cluster)
        }
    }
}

/// Sends a request every five seconds for 140 seconds, then opens a watch and waits for its first
/// event.
func useForLongerThanACredentialLasts(_ cluster: LiveCluster) async throws {
    let start = ContinuousClock.now
    while ContinuousClock.now - start < .seconds(140) {
        _ = try await cluster.namespaces()
        try await Task.sleep(for: .seconds(5))
    }
    let changes = ChangeCounter(cluster.changes(try await KindCluster.type("namespaces", in: cluster), namespace: nil, labelSelector: nil))
    defer { changes.stop() }
    try await eventually("the watch's first event", timeout: .seconds(10)) { changes.value > 0 }
}
