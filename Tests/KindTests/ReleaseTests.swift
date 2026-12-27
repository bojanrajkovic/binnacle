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

    @Test func showsMissingForAnObjectThatIsNotInTheCluster() async throws {
        try await TestNamespace.with { namespace, cluster in
            try await createRecord(in: namespace)
            let release = try #require(try await cluster.releases(namespace: namespace.name, labelSelector: nil).releases.first)
            let types = try await cluster.resourceTypes()

            let contents = try await cluster.contents(of: release, types: types, known: nil)
            #expect(contents.problem == nil)
            let table = try await cluster.table(of: contents, in: release, types: types, labelSelector: nil)
            try #require(table.rows.map(\.name) == ["web", "ledger-config"])
            #expect(table.rows[0].type?.id == "deployments.apps")
            #expect(table.rows[1].cells[3].text == "Missing")

            try await KindCluster.with("oidc-service") { viewer in
                let contents = try await viewer.contents(of: release, types: types, known: nil)
                #expect(contents.problem?.hasPrefix("This list has only workloads.") == true)
            }
        }
    }

    @Test func readsEachRevisionsValues() async throws {
        try await TestNamespace.with { namespace, cluster in
            try await createRecord(in: namespace, revision: 9)
            try await createRecord(in: namespace, revision: 10)
            let release = try #require(try await cluster.releases(namespace: namespace.name, labelSelector: nil).releases.first)
            let revisions = try await cluster.revisions(of: release)
            try #require(revisions.map(\.number) == [10, 9])
            #expect(try await cluster.record(of: revisions[1]).values == "replicas: 9\n")
        }
    }

    /// Stores a record as Helm does. Its values set `replicas` to the revision's number.
    private func createRecord(in namespace: TestNamespace, revision: Int = 1) async throws {
        let manifest = """
            ---
            apiVersion: v1
            kind: ConfigMap
            metadata: {name: ledger-config}
            ---
            apiVersion: apps/v1
            kind: Deployment
            metadata: {name: web}
            """
        let record = try JSONSerialization.data(withJSONObject: [
            "chart": ["metadata": ["name": "ledger", "version": "1.0.0"]], "manifest": manifest, "config": ["replicas": revision],
        ])

        let transport = try Transport(KindCluster.kubeconfig().connection(context: KindCluster.admin))
        defer { transport.invalidate() }
        try await transport.post("/api/v1/namespaces/\(namespace.name)/secrets", [
            "apiVersion": "v1", "kind": "Secret", "type": "helm.sh/release.v1",
            "metadata": [
                "name": "sh.helm.release.v1.ledger.v\(revision)",
                "labels": ["owner": "helm", "name": "ledger", "version": "\(revision)", "status": "deployed"],
            ],
            // The record is encoded twice: Helm encodes it in Base64, and Secret data is always
            // Base64.
            "data": ["release": Data(record.base64EncodedString().utf8).base64EncodedString()],
        ])
    }
}
