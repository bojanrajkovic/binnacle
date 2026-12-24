import Foundation
import KubeKit
import Testing
@testable import StateKit

@MainActor
@Suite struct AppModelTests {
    let settings: Settings

    init() throws {
        let suite = "binnacle-tests-\(UUID().uuidString)"
        settings = Settings(defaults: try #require(UserDefaults(suiteName: suite)))
    }

    private func kubeconfig(context: String) throws -> Kubeconfig {
        try Kubeconfig(documents: ["""
            apiVersion: v1
            kind: Config
            current-context: \(context)
            clusters: [{name: lab, cluster: {server: "https://lab.example"}}]
            users: [{name: alice, user: {token: invented}}]
            contexts: [{name: \(context), context: {cluster: lab, user: alice}}]
            """])
    }

    @Test func reloadingReadsTheSourceAgain() throws {
        var name = "lab-east"
        let app = AppModel(settings: settings, source: .kubeconfig { try self.kubeconfig(context: name) })
        #expect(app.initialContext?.name == "lab-east")
        name = "lab-west"
        app.reloadKubeconfig()
        #expect(app.contexts.map(\.name) == ["lab-west"])
        #expect(app.currentContext == "lab-west")
    }

    @Test func aFailedLoadSetsKubeconfigProblem() {
        let app = AppModel(settings: settings, source: .kubeconfig { throw KubeconfigError.noFiles(["/invented"]) })
        #expect(app.contexts.isEmpty)
        #expect(app.kubeconfigProblem == KubeconfigError.noFiles(["/invented"]).errorDescription)
    }
}
