import Foundation
import KubeKit
import Testing
@testable import StateKit

@MainActor
@Suite struct ContextSyncTests {
    let settings: Settings

    init() throws {
        settings = Settings(defaults: try #require(UserDefaults(suiteName: "binnacle-tests-\(UUID().uuidString)")))
    }

    private func kubeconfig(_ user: String = "token: invented") throws -> Kubeconfig {
        try Kubeconfig(documents: ["""
            apiVersion: v1
            kind: Config
            clusters: [{name: lab, cluster: {server: "https://lab.example"}}]
            users: [{name: alice, user: {\(user)}}, {name: bob, user: {exec: {apiVersion: v1, command: kubelogin}}}]
            contexts: [{name: lab, context: {cluster: lab, user: alice}}, {name: sso, context: {cluster: lab, user: bob}}]
            """])
    }

    private func context(_ name: String, token: String = "a") throws -> StoredContext {
        let document = """
            {"apiVersion": "v1", "kind": "Config", "clusters": [{"name": "c", "cluster": {"server": "https://lab.example"}}],
            "users": [{"name": "u", "user": {"token": "\(token)"}}], "contexts": [{"name": "\(name)", "context": {"cluster": "c", "user": "u"}}]}
            """
        return StoredContext(name: name, document: Data(document.utf8))
    }

    private func synced(_ name: String, mac: String = "this", token: String = "a", readOnly: Bool = false) throws -> SyncedContext {
        SyncedContext(mac: mac, context: try context(name, token: token), isReadOnly: readOnly)
    }

    // MARK: - On the Mac

    @Test func onlyChangedContextsAreSaved() throws {
        let stored = [try synced("same"), try synced("token"), try synced("read-only")]
        let wanted = [try synced("same"), try synced("token", token: "b"), try synced("read-only", readOnly: true), try synced("new")]
        let changes = SyncChanges(stored: stored, wanted: wanted, mac: "this")
        #expect(changes.save.map(\.context.name) == ["token", "read-only", "new"])
        #expect(changes.remove.isEmpty)
    }

    @Test func aMacRemovesOnlyItsOwnContexts() throws {
        let stored = [try synced("gone"), try synced("gone", mac: "other"), try synced("kept", mac: "other")]
        let changes = SyncChanges(stored: stored, wanted: [], mac: "this")
        #expect(changes.save.isEmpty)
        #expect(changes.remove == [try synced("gone")])
    }

    @Test func aMacSyncsTheContextsThatAnotherDeviceCanUse() throws {
        settings.setReadOnly(true, context: "lab")
        let app = AppModel(settings: settings, source: .kubeconfigs { [try self.kubeconfig()] })
        let synced = try #require(app.contextsToSync)
        #expect(synced.map(\.context.name) == ["lab"])
        #expect(synced.first?.isReadOnly == true)
        #expect(synced.first?.mac == thisMac)
        #expect(thisMac != UUID(uuid: UUID_NULL).uuidString)
    }

    @Test func contextsToSyncIsNilWhenTheKubeconfigFailsToLoad() {
        let app = AppModel(settings: settings, source: .kubeconfigs { throw KubeconfigError.noFiles(["/invented"]) })
        #expect(app.contextsToSync == nil)
    }

    // MARK: - On the iPhone and iPad

    @Test func anImportedContextReplacesASyncedOne() throws {
        let device = DeviceContexts(
            imported: [try context("lab", token: "imported")],
            synced: [try synced("lab", mac: "b"), try synced("prod", mac: "b", token: "b"), try synced("prod", mac: "a", token: "a")])
        #expect(device.all == [try context("lab", token: "imported"), try context("prod", token: "a")])
        #expect(device.synced == [try synced("prod", mac: "a", token: "a")])
    }

    @Test func aContextMarkedReadOnlyOnTheMacIsReadOnlyOnTheDevice() throws {
        var contexts = DeviceContexts(imported: [], synced: [try synced("lab", readOnly: true)])
        let app = AppModel(settings: settings, source: .device { contexts })
        #expect(app.isSynced("lab"))
        #expect(settings.isReadOnly("lab"))
        settings.setReadOnly(false, context: "lab")
        #expect(settings.isReadOnly("lab"))

        contexts = DeviceContexts(imported: [], synced: [try synced("lab")])
        app.reloadKubeconfig()
        #expect(!settings.isReadOnly("lab"))
    }

    @Test func changedContextsReturnsTheContextsThatChangedOnTheMac() throws {
        var contexts = DeviceContexts(imported: [try context("own")], synced: [try synced("same"), try synced("token"), try synced("gone")])
        let app = AppModel(settings: settings, source: .device { contexts })
        #expect(app.changedContexts() == [])
        contexts = DeviceContexts(imported: [try context("own")], synced: [try synced("same"), try synced("token", token: "b"), try synced("new")])
        #expect(app.changedContexts() == ["token", "gone", "new"])
    }
}
