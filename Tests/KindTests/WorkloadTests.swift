import Foundation
import Network
import Testing
@testable import KubeKit

/// Changes a Deployment and connects to its pod. Each test creates its own namespace for the
/// Deployment.
@Suite(.enabled(if: KindCluster.isAvailable))
struct WorkloadTests {
    @Test func scalingRestartingAndDeletingAPodEachFireChanges() async throws {
        try await TestNamespace.with { namespace, cluster in
            let deployments = ChangeCounter(cluster.changes(namespace.deployment.type, namespace: namespace.name, labelSelector: nil))
            defer { deployments.stop() }
            // A watch starts with an event for each object that already exists.
            try await eventually("the watch's first event") { deployments.value > 0 }

            var seen = deployments.value
            try await cluster.scale(namespace.deployment, replicas: 2)
            try await eventually("a change after scaling") { deployments.value > seen }
            try await eventually("two ready pods") { try await namespace.readyPods(cluster).count == 2 }

            seen = deployments.value
            try await cluster.restart(namespace.deployment)
            try await eventually("a change after restarting") { deployments.value > seen }
            let template = try await cluster.object(namespace.deployment).spec.template.metadata.annotations
            #expect(template["kubectl.kubernetes.io/restartedAt"].string != nil)

            let pods = try await KindCluster.type("pods", in: cluster)
            let podChanges = ChangeCounter(cluster.changes(pods, namespace: namespace.name, labelSelector: nil))
            defer { podChanges.stop() }
            try await eventually("the pod watch's first event") { podChanges.value > 0 }
            try await eventually("the restart to finish", timeout: .seconds(120)) {
                try await namespace.readyPods(cluster).count == 2
            }
            let victim = try #require(try await namespace.readyPods(cluster).first)
            seen = podChanges.value
            try await cluster.delete(ObjectRef(type: pods, namespace: namespace.name, name: victim.name))
            try await eventually("a change after deleting a pod") { podChanges.value > seen }
            try await eventually("the deleted pod to disappear", timeout: .seconds(60)) {
                try await !cluster.pods(for: namespace.deployment).contains { $0.name == victim.name }
            }
        }
    }

    @Test func updatingFromYAML() async throws {
        try await TestNamespace.with { namespace, cluster in
            let ref = namespace.deployment
            /// Updates the Deployment with edited YAML, and retries if the rollout changes the object
            /// between the read and the update.
            func edit(dryRun: Bool, _ change: (String) -> String) async throws -> (sent: String, result: String) {
                for _ in 0..<10 {
                    let sent = change(try await cluster.yaml(ref))
                    do { return (sent, try await cluster.update(ref, yaml: sent, dryRun: dryRun)) } catch TransportError.status(409, _) {}
                }
                throw TimedOut(what: "the Deployment to stop changing")
            }
            func paused(_ yaml: String) -> String { yaml.replacing("\nspec:\n", with: "\nspec:\n  paused: true\n") }

            #expect(try await edit(dryRun: true, paused).result.contains("  paused: true\n"))
            #expect(try await cluster.object(ref).spec.paused.bool == nil)

            let applied = try await edit(dryRun: false, paused)
            #expect(try await cluster.object(ref).spec.paused.bool == true)
            #expect(!applied.result.contains("managedFields"))

            do {
                _ = try await cluster.update(ref, yaml: applied.sent, dryRun: true)
                Issue.record("the server accepted an old version")
            } catch TransportError.status(let code, let message) {
                #expect(code == 409)
                #expect(message.contains("the object has been modified"))
            }

            do {
                _ = try await edit(dryRun: true) { $0.replacing("\nspec:\n", with: "\nspec:\n  replicsa: 2\n") }
                Issue.record("the server accepted a misspelled field")
            } catch TransportError.status(let code, let message) {
                #expect(code == 400)
                #expect(message.contains("spec.replicsa"))
            }
        }
    }

    @Test func updatingADeletedObjectFails() async throws {
        try await TestNamespace.with { namespace, cluster in
            let yaml = try await cluster.yaml(namespace.deployment)
            try await cluster.delete(namespace.deployment)
            await #expect(throws: TransportError.self) { try await cluster.update(namespace.deployment, yaml: yaml, dryRun: false) }
            await #expect(throws: TransportError.self) { try await cluster.object(namespace.deployment) }
        }
    }

    @Test func execRunsACommandAndReportsItsExitCode() async throws {
        try await TestNamespace.with { namespace, cluster in
            let pod = try #require(try await namespace.readyPods(cluster).first)
            let connection = try await cluster.exec(pod: pod, container: "web", command: ["sh", "-c", "echo hello from exec; exit 3"], terminal: true)
            defer { connection.close() }

            var output = Data()
            var status: ExecStatus?
            while status == nil, let frame = try await connection.receive() {
                switch frame {
                case .output(let data), .errorOutput(let data): output.append(data)
                case .status(let ended): status = ended
                }
            }
            #expect(String(decoding: output, as: UTF8.self).contains("hello from exec"))
            #expect(status == .exited(code: 3))
        }
    }

    @Test func aPortForwardReachesTheContainersHTTPServer() async throws {
        try await TestNamespace.with { namespace, cluster in
            let pod = try #require(try await namespace.readyPods(cluster).first)
            let connection = try await cluster.forward(pod: pod, port: TestNamespace.port)
            defer { connection.close() }

            try await connection.send(Data("GET / HTTP/1.0\r\n\r\n".utf8))
            var response = Data()
            while let frame = try await connection.receive() {
                switch frame {
                case .data(let data): response.append(data)
                case .error(let message): Issue.record("the kubelet reported \(message)")
                case .opened: continue
                }
                if String(decoding: response, as: UTF8.self).contains("binnacle") { break }
            }
            let text = String(decoding: response, as: UTF8.self)
            #expect(text.prefix { $0 != "\r" }.contains(" 200 "))
            #expect(text.contains("binnacle"))
        }
    }

    @Test func readsAContainersLog() async throws {
        try await TestNamespace.with { namespace, cluster in
            let pod = try #require(try await namespace.readyPods(cluster).first)
            var lines: [String] = []
            for try await line in try await cluster.logs(pod: pod, options: LogOptions(follow: false)) {
                lines.append(line)
            }
            #expect(lines.contains { $0.hasSuffix("started") })
        }
    }
}
