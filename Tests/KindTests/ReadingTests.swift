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
}
