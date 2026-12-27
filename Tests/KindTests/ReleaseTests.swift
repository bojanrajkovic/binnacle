import Foundation
import Testing
@testable import KubeKit

/// Lists releases from a Helm record that each test creates in its own namespace.
@Suite(.enabled(if: KindCluster.isAvailable))
struct ReleaseTests {
    @Test func creatingARecordFiresAChangeAndListsTheRelease() async throws {
        try await TestNamespace.with { namespace, cluster in
            let changes = ChangeCounter(cluster.releaseChanges(namespace: namespace.name))
            defer { changes.stop() }
            // The watch on Deployments starts with an event for `web`.
            try await eventually("the first event") { changes.value > 0 }
            #expect(try await cluster.releases(namespace: namespace.name, labelSelector: nil) == .empty)

            try await createRecord(in: namespace)
            try await eventually("the release to appear") {
                try await cluster.releases(namespace: namespace.name, labelSelector: nil).releases.map(\.id.name) == ["ledger"]
            }
        }
    }

    @Test func aUserWhoCannotListSecretsSeesWhatIsMissing() async throws {
        try await TestNamespace.with { namespace, _ in
            try await createRecord(in: namespace)
            try await KindCluster.with("oidc-service") { viewer in
                let list = try await viewer.releases(namespace: namespace.name, labelSelector: nil)
                #expect(list.releases.isEmpty)
                #expect(list.problem?.contains("can't list Secrets") == true)
            }
        }
    }

    private func createRecord(in namespace: TestNamespace) async throws {
        let transport = try Transport(KindCluster.kubeconfig().connection(context: KindCluster.admin))
        defer { transport.invalidate() }
        try await transport.post("/api/v1/namespaces/\(namespace.name)/secrets", [
            "apiVersion": "v1", "kind": "Secret", "type": "helm.sh/release.v1",
            "metadata": [
                "name": "sh.helm.release.v1.ledger.v1",
                "labels": ["owner": "helm", "name": "ledger", "version": "1", "status": "deployed"],
            ],
        ])
    }
}
