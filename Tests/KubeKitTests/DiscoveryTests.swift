import Foundation
import Synchronization
import Testing
@testable import KubeKit

@Suite struct DiscoveryTests {
    /// The API server's responses by path. `get` throws HTTP 503 for any other path, because the API
    /// server returns 503 for a group whose own server is down.
    private static let responses = [
        "/api": #"{"kind": "APIVersions", "versions": ["v1"]}"#,
        "/apis": """
            {"kind": "APIGroupList", "groups": [
              {"name": "metrics.k8s.io", "versions": [{"groupVersion": "metrics.k8s.io/v1beta1", "version": "v1beta1"}]},
              {"name": "autoscaling", "versions": [
                {"groupVersion": "autoscaling/v2", "version": "v2"}, {"groupVersion": "autoscaling/v1", "version": "v1"}]}]}
            """,
        "/api/v1": """
            {"kind": "APIResourceList", "groupVersion": "v1", "resources": [
              {"name": "pods", "singularName": "pod", "namespaced": true, "kind": "Pod", "verbs": ["get", "list"], "shortNames": ["po"]},
              {"name": "nodes", "singularName": "node", "namespaced": false, "kind": "Node", "verbs": ["list"]}]}
            """,
        "/apis/autoscaling/v2": Self.autoscalers,
        "/apis/autoscaling/v1": Self.autoscalers,
    ]
    private static let autoscalers = """
        {"kind": "APIResourceList", "resources": [
          {"name": "horizontalpodautoscalers", "namespaced": true, "kind": "HorizontalPodAutoscaler", "verbs": ["list"], "shortNames": ["hpa"]}]}
        """

    private static func get(_ path: String) throws -> Data {
        guard let body = responses[path] else { throw TransportError.status(503, message: "service unavailable") }
        return Data(body.utf8)
    }

    @Test(arguments: [
        .failure(TransportError.status(503, message: "service unavailable")), .failure(URLError(.timedOut)), .success(Data("<html>".utf8)),
    ] as [Result<Data, any Error>])
    func listsTypesAndSkipsABrokenGroup(response: Result<Data, any Error>) async throws {
        let failures = Mutex<[String]>([])
        let types = try await ResourceType.discover(get: { path in
            path == "/apis/metrics.k8s.io/v1beta1" ? try response.get() : try Self.get(path)
        }) { groupVersion, _ in failures.withLock { $0.append(groupVersion) } }

        #expect(types.map(\.id) == ["pods", "nodes", "horizontalpodautoscalers.autoscaling"])
        #expect(types.map(\.version) == ["v1", "v1", "v2"])
        #expect(types.map(\.namespaced) == [true, false, true])
        #expect(types.map(\.shortNames) == [["po"], [], ["hpa"]])
        #expect(failures.withLock(\.self) == ["metrics.k8s.io/v1beta1"])
    }

    @Test(arguments: ["/api", "/apis"])
    func failsWhenAGroupListRequestFails(path: String) async {
        await #expect(throws: TransportError.status(503, message: "service unavailable")) {
            try await ResourceType.discover(get: { try Self.get($0 == path ? "/down" : $0) }) { _, _ in }
        }
    }

    @Test(arguments: [URLError(.networkConnectionLost), TransportError.status(429, message: "too many requests"), TransportError.status(401, message: "unauthorized")] as [any Error])
    func failsWhenTheErrorIsNotAboutOneGroup(error: any Error) async {
        await #expect(throws: (any Error).self) {
            try await ResourceType.discover(get: { path in
                guard path != "/apis/autoscaling/v2" else { throw error }
                return try Self.get(path)
            }) { _, _ in }
        }
    }
}
