import Foundation
import Testing
@testable import KubeKit

@Suite struct ReleaseHistoryTests {
    private func revision(_ number: Int) -> ReleaseRevision {
        ReleaseRevision(number: number, status: "superseded", updated: nil, record: ObjectRef(type: .secret, namespace: "shop", name: "v\(number)"))
    }

    private func release(_ name: String = "edge-proxy", manager: ReleaseManager = .helm) -> Release {
        Release(
            id: .init(namespace: "ingress", name: name), manager: manager, charts: [], hasUnlabeledWorkload: false, ready: nil,
            history: .latest(revision(8)), workloads: [], source: nil)
    }

    @Test func comparesWithTheNextOlderRevisionThatHelmKept() {
        let revisions = [8, 7, 4].map(revision)
        #expect(revisions.base(for: revisions[1], .previous)?.number == 4)
        #expect(revisions.base(for: revisions[2], .previous) == nil)
        #expect(revisions.base(for: revisions[2], .current)?.number == 8)
        #expect(revisions.base(for: revisions[0], .current) == nil)
    }

    @Test func rollbackCommandIncludesTheNamespaceAndContext() {
        #expect(release().rollbackCommand(to: revision(7), context: "prod-us-east")
            == "helm rollback edge-proxy 7 --namespace ingress --kube-context prod-us-east")
    }

    @Test(arguments: [
        ("admin@prod", "admin@prod"),
        ("arn:aws:eks:us-east-1:1234:cluster/prod", "arn:aws:eks:us-east-1:1234:cluster/prod"),
        ("my cluster; rm x", "'my cluster; rm x'"),
        ("sam's $HOME", #"'sam'\''s $HOME'"#),
        ("", "''"),
    ])
    func rollbackCommandQuotesTheContext(context: String, quoted: String) {
        #expect(release().rollbackCommand(to: revision(7), context: context).hasSuffix("--kube-context \(quoted)"))
    }

    @Test func refusesARollbackThatAnotherToolMayUndo() {
        #expect(release().rollbackRefusal == nil)
        #expect(release(manager: .flux).rollbackRefusal?.contains("Flux") == true)
        #expect(release(manager: .argoCD).rollbackRefusal?.contains("Argo CD") == true)
    }

    @Test func readsHelmsMessageNotesAndValues() throws {
        let record = try HelmRecord(secret: JSONValue(json: fixture("release-record")))
        #expect(record.message.hasPrefix("Upgrade \"ledger\" failed"))
        #expect(record.notes == "Connect to ledger on port 80.\n")
        #expect(record.values == "config:\n  currency: USD\nimage: registry.invalid/ledger:9\nreplicas: 2\n")
    }

    @Test func yamlPreservesTypesAndSortsKeys() throws {
        let values = try JSONValue(json: Data(#"{"tag":"9","on":"true","count":3,"ratio":0.5,"off":null,"script":"a\nb\n","list":[true]}"#.utf8))
        let yaml = try values.yaml
        #expect(yaml == """
            count: 3
            list:
            - true
            'off': null
            'on': 'true'
            ratio: 0.5
            script: |
              a
              b
            tag: '9'

            """)
    }
}
