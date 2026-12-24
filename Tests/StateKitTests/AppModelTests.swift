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
        let app = AppModel(settings: settings, source: .kubeconfigs { [try self.kubeconfig(context: name)] })
        #expect(app.initialContext?.name == "lab-east")
        name = "lab-west"
        app.reloadKubeconfig()
        #expect(app.contexts.map(\.name) == ["lab-west"])
        #expect(app.currentContext == "lab-west")
    }

    @Test func aFailedLoadSetsKubeconfigProblem() {
        let app = AppModel(settings: settings, source: .kubeconfigs { throw KubeconfigError.noFiles(["/invented"]) })
        #expect(app.contexts.isEmpty)
        #expect(app.kubeconfigProblem == KubeconfigError.noFiles(["/invented"]).errorDescription)
    }

    @Test func aFailedReloadClearsTheOldCredentials() async throws {
        var works = true
        let app = AppModel(settings: settings, source: .kubeconfigs {
            guard works else { throw KubeconfigError.noFiles(["/invented"]) }
            return [try self.kubeconfig(context: "lab")]
        })
        let context = try #require(app.initialContext)
        works = false
        app.reloadKubeconfig()
        #expect(app.contexts.isEmpty)
        #expect(app.currentContext == nil)
        await #expect(throws: KubeconfigError.unusableContext("lab")) { try await app.connect(to: context) }
    }

    /// Both kubeconfigs name their cluster `lab` and their user `alice`.
    @Test func severalKubeconfigsStaySeparate() async throws {
        let app = AppModel(settings: settings, source: .kubeconfigs {
            [try self.kubeconfig(context: "east"), try self.kubeconfig(context: "west"), try self.kubeconfig(context: "east")]
        })
        #expect(app.contexts.map(\.name) == ["east", "west"])
        #expect(app.currentContext == "east")
        for context in app.contexts { _ = try await app.connect(to: context) }
        await app.shutdown()
    }

    @Test func closingAClientMakesTheNextConnectOpenANewOne() async throws {
        let app = AppModel(settings: settings, source: .kubeconfigs { [try self.kubeconfig(context: "lab")] })
        let context = try #require(app.initialContext)
        let first = try #require(try await app.connect(to: context) as? LiveCluster)
        #expect(try await app.connect(to: context) as? LiveCluster === first)
        await app.closeClient(for: "lab")
        #expect(try await app.connect(to: context) as? LiveCluster !== first)
        await app.shutdown()
    }
}
