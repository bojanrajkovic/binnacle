import Foundation
import Testing
@testable import KubeKit

/// Reads the server version, discovery, namespaces, and a control-plane pod in `kube-system`.
@Suite(.enabled(if: KindCluster.isAvailable))
struct ReadingTests {
    @Test func reportsAV1ServerVersion() async throws {
        let version = try await KindCluster.with { try await $0.serverVersion() }
        #expect(version.hasPrefix("v1."))
    }

    @Test func discoversCoreAndGroupedTypes() async throws {
        let ids = try await KindCluster.with { try await $0.resourceTypes() }.map(\.id)
        #expect(ids.contains("pods"))
        #expect(ids.contains("namespaces"))
        #expect(ids.contains("deployments.apps"))
    }

    @Test func listsNamespaces() async throws {
        let namespaces = try await KindCluster.with { try await $0.namespaces() }
        #expect(namespaces.contains("kube-system"))
        #expect(namespaces.contains("dex"))
    }

    @Test func readsAPodsTableRowYAMLAndEvents() async throws {
        try await KindCluster.with { cluster in
            let pods = try await KindCluster.type("pods", in: cluster)
            let table = try await cluster.table(pods, namespace: "kube-system", labelSelector: "component=kube-apiserver", fieldSelector: nil)
            let row = try #require(table.rows.first)
            #expect(row.name.hasPrefix("kube-apiserver-"))
            #expect(table.columns.map(\.name).contains("Status"))

            let ref = ObjectRef(type: pods, namespace: "kube-system", name: row.name)
            #expect(try await cluster.yaml(ref).contains("kind: Pod"))
            _ = try await cluster.events(for: ref)
        }
    }

    /// Trusts only Dex's certificate authority, which didn't issue the API server's certificate.
    @Test func aCertificateFromAnotherAuthorityIsRejected() async throws {
        var kubeconfig = try KindCluster.kubeconfig()
        let authority = try Data(contentsOf: URL(fileURLWithPath: try #require(KindCluster.kubeconfigPath)).deletingLastPathComponent().appending(path: "tls/ca.crt"))
        for index in kubeconfig.merged.clusters?.indices ?? 0..<0 {
            kubeconfig.merged.clusters?[index].cluster.certificateAuthorityData = authority
        }
        let info = try #require(kubeconfig.contexts.first { $0.name == KindCluster.admin })
        let cluster = try await LiveCluster(kubeconfig: kubeconfig, context: info)
        // `serverVersion` uses `Transport`, and `resourceTypes` uses swiftkube.
        let error = await #expect(throws: URLError.self) { try await cluster.serverVersion() }
        await #expect(throws: (any Error).self) { try await cluster.resourceTypes() }
        await cluster.shutdown()
        #expect(error?.code == .serverCertificateUntrusted, "\(String(describing: error))")
    }
}
