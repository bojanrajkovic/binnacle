import Foundation
import Testing
@testable import KubeKit

@Suite struct ResourceTypeTests {
    static let discovery: [(groupVersion: String, resources: [DiscoveredResource])] = [
        ("v1", [
            .init(name: "pods", kind: "Pod", namespaced: true, shortNames: ["po"], verbs: ["get", "list", "watch", "delete"]),
            .init(name: "pods/log", kind: "Pod", namespaced: true, verbs: ["get"]),
            .init(name: "bindings", kind: "Binding", namespaced: true, verbs: ["create"]),
            .init(name: "nodes", kind: "Node", namespaced: false, shortNames: ["no"], verbs: ["get", "list", "watch"]),
        ]),
        ("apps/v1", [
            .init(name: "deployments", kind: "Deployment", namespaced: true, shortNames: ["deploy"], verbs: ["get", "list", "watch", "delete", "patch"]),
            .init(name: "deployments/scale", kind: "Scale", namespaced: true, verbs: ["get", "patch"]),
            .init(name: "daemonsets", kind: "DaemonSet", namespaced: true, shortNames: ["ds"], verbs: ["get", "list", "patch"]),
        ]),
        ("autoscaling/v2", [.init(name: "horizontalpodautoscalers", kind: "HorizontalPodAutoscaler", namespaced: true, shortNames: ["hpa"], verbs: ["list"])]),
        ("autoscaling/v1", [.init(name: "horizontalpodautoscalers", kind: "HorizontalPodAutoscaler", namespaced: true, shortNames: ["hpa"], verbs: ["list"])]),
        ("cert-manager.io/v1", [.init(name: "certificates", kind: "Certificate", namespaced: true, shortNames: ["cert"], verbs: ["list", "delete"])]),
        ("events.k8s.io/v1", [.init(name: "events", kind: "Event", namespaced: true, shortNames: ["ev"], verbs: ["list"])]),
        ("metrics.k8s.io/v1beta1", [.init(name: "pods", kind: "PodMetrics", namespaced: true, verbs: ["get", "list"])]),
        ("example.dev/v1", [.init(name: "pods", kind: "Pod", namespaced: true, verbs: ["list"])]),
    ]
    let types = ResourceType.catalog(from: discovery)

    @Test func dropsSubresourcesAndTypesThatCannotBeListed() {
        #expect(!types.contains { $0.resource.contains("/") })
        #expect(!types.contains { $0.resource == "bindings" })
    }

    @Test func keepsTheFirstVersionOfAResource() {
        #expect(types.filter { $0.resource == "horizontalpodautoscalers" }.map(\.version) == ["v2"])
    }

    @Test func marksScalableTypesFromTheScaleSubresource() throws {
        #expect(try #require(ResourceType.named("deploy", in: types)).scalable)
        #expect(try #require(ResourceType.named("ds", in: types)).scalable == false)
    }

    @Test func buildsApiPaths() throws {
        let pods = try #require(ResourceType.named("pods", in: types))
        let deployments = try #require(ResourceType.named("deployments", in: types))
        let nodes = try #require(ResourceType.named("nodes", in: types))
        #expect(pods.path(namespace: nil) == "/api/v1/pods")
        #expect(pods.path(namespace: "payments", name: "web-0", subresource: "log") == "/api/v1/namespaces/payments/pods/web-0/log")
        #expect(deployments.path(namespace: "payments") == "/apis/apps/v1/namespaces/payments/deployments")
        #expect(nodes.path(namespace: "payments", name: "n1") == "/api/v1/nodes/n1")
    }

    @Test(arguments: [("Pod", "Pods"), ("StatefulSet", "Stateful Sets"), ("NetworkPolicy", "Network Policies"), ("Ingress", "Ingresses"), ("HorizontalPodAutoscaler", "Horizontal Pod Autoscalers"), ("Gateway", "Gateways"), ("Endpoints", "Endpoints"), ("ComponentStatus", "Component Statuses")])
    func titlesArePluralWords(kind: String, title: String) {
        #expect(ResourceType(group: "", version: "v1", resource: "x", kind: kind, namespaced: true).title == title)
    }

    @Test func findsTypesByAnyNameAndPrefersBuiltIns() throws {
        #expect(ResourceType.named("PO", in: types)?.id == "pods")
        #expect(ResourceType.named("certificate", in: types)?.id == "certificates.cert-manager.io")
        #expect(ResourceType.named("pods.example.dev", in: types)?.group == "example.dev")
        #expect(ResourceType.named("nope", in: types) == nil)
    }

    @Test func groupsCoreFirstThenBuiltInsThenCustomWithoutMetrics() {
        let names = ResourceGroup.sections(for: types).map(\.name)
        #expect(names == ["core", "apps", "autoscaling", "events.k8s.io", "cert-manager.io", "example.dev"])
    }

    @Test func capabilitiesFollowKindAndVerbs() throws {
        let deployments = try #require(ResourceType.named("deploy", in: types))
        let nodes = try #require(ResourceType.named("nodes", in: types))
        #expect(deployments.canRestart && deployments.hasLogs && deployments.canDelete)
        #expect(!nodes.canDelete && !nodes.canRestart && !nodes.canForward)
    }
}

@Suite struct CommandTests {
    let types = ResourceType.catalog(from: ResourceTypeTests.discovery)

    @Test func resourceNamesAndShortNames() throws {
        let pods = try #require(ResourceType.named("pods", in: types))
        #expect(Command.parse("po", types: types) == .resource(pods, namespace: nil))
        #expect(Command.parse("pods kube-system", types: types) == .resource(pods, namespace: .named("kube-system")))
        #expect(Command.parse("pods all", types: types) == .resource(pods, namespace: .all))
    }

    @Test func contextNamespaceAndForwards() {
        #expect(Command.parse("ctx staging", types: types) == .context("staging"))
        #expect(Command.parse("ctx my cluster", types: types) == .context("my cluster"))
        #expect(Command.parse("ns payments", types: types) == .namespace(.named("payments")))
        #expect(Command.parse("ns -A", types: types) == .namespace(.all))
        #expect(Command.parse("pf", types: types) == .forwards)
    }

    @Test func unknownInputExplainsItself() {
        #expect(Command.parse("frobnicate", types: types) == .unknown("No resource type is called frobnicate."))
        #expect(Command.parse("ctx", types: types) == .unknown("Name a context: ctx <name>."))
        #expect(Command.parse("   ", types: types) == .unknown("Type a resource name, such as pods."))
    }

    @Test func ownerCommandParsesKindAndName() {
        #expect(Command.parse("owner Deployment/checkout-api", types: types) == .owner("Deployment/checkout-api"))
        #expect(Command.parse("owner", types: types) == .owner(""))
    }

    @Test func completionsRankExactThenPrefixThenContains() {
        func names(_ text: String) -> [String] {
            Command.completions(for: text, types: types, owners: []).compactMap { if case .type(let type) = $0 { type.resource } else { nil } }
        }
        #expect(names("po").first == "pods")
        #expect(names("dep") == ["deployments"])
        #expect(names("auto") == ["horizontalpodautoscalers"])
        #expect(names("").isEmpty)
    }

    @Test func ownerCompletionsPutTheControllerFirstAndFilterByName() {
        func owner(_ kind: String, _ name: String, controller: Bool = false) -> OwnerReference {
            OwnerReference(apiVersion: "apps/v1", kind: kind, name: name, uid: name, controller: controller)
        }
        let owners = [owner("Deployment", "checkout-api"), owner("Deployment", "checkout-worker"), owner("StatefulSet", "ledger", controller: true)]
        func names(_ text: String) -> [String] {
            Command.completions(for: text, types: types, owners: owners).compactMap { if case .owner(let owner) = $0 { owner.name } else { nil } }
        }
        #expect(names("owner ") == ["ledger", "checkout-api", "checkout-worker"])
        #expect(names("owner") == ["ledger", "checkout-api", "checkout-worker"])
        #expect(names("owner WORKER") == ["checkout-worker"])
        #expect(names("owner statefulset/") == ["ledger"])
        #expect(names("owner nothing").isEmpty)
    }

    @Test func nsAndCtxListMatchingNamespacesAndContexts() {
        func lines(_ text: String) -> [String] {
            Command.completions(for: text, types: types, owners: [], namespaces: ["my-prod", "prod-eu", "prod"], contexts: ["Lab", "staging"])
                .map { $0.line(replacing: text) }
        }
        #expect(lines("ns prod") == ["ns prod", "ns prod-eu", "ns my-prod"])
        #expect(lines("ns ").first == "ns all")
        #expect(Command.completions(for: "ns a", types: types, owners: [], namespaces: ["a"]) == [.namespace(.named("a"))])
        #expect(lines("ctx") == ["ctx Lab", "ctx staging"])
        #expect(lines("ctx la") == ["ctx Lab"])
        #expect(!lines("ns").contains("ns prod"))
    }

    @Test func aTypeCompletionKeepsTheNamespaceAndAnOwnerCompletionNamesTheOwner() throws {
        let pods = try #require(ResourceType.named("pods", in: types))
        let owner = OwnerReference(apiVersion: "apps/v1", kind: "Deployment", name: "checkout-api", uid: "x", controller: false)
        #expect(Completion.type(pods).line(replacing: "po kube-system") == "pods kube-system")
        #expect(Completion.type(pods).line(replacing: "po") == "pods")
        #expect(Completion.owner(owner).line(replacing: "owner che") == "owner Deployment/checkout-api")
    }
}

@Suite struct KubeconfigTests {
    static let first = """
        apiVersion: v1
        kind: Config
        current-context: prod
        clusters:
          - name: prod
            cluster: { server: "https://prod.example.com:6443" }
        users:
          - name: sre
            user: { token: abc }
        contexts:
          - name: prod
            context: { cluster: prod, user: sre, namespace: payments }
        """
    static let second = """
        apiVersion: v1
        kind: Config
        current-context: staging
        clusters:
          - name: staging
            cluster: { server: "https://staging.example.com:6443" }
        users:
          - name: sre
            user: { token: other }
        contexts:
          - name: staging
            context: { cluster: staging, user: sre }
          - name: prod
            context: { cluster: staging, user: sre }
        """

    @Test func mergesFilesWithTheFirstWinning() throws {
        let config = try Kubeconfig(documents: [Self.first, Self.second])
        #expect(config.contexts.map(\.name) == ["prod", "staging"])
        #expect(config.current == "prod")
        #expect(config.contexts[0] == ContextInfo(name: "prod", cluster: "prod", user: "sre", namespace: "payments"))
        #expect(config.contexts[1].namespace == nil)
    }

    @Test func readsThePathListFromTheEnvironment() {
        let home = URL(fileURLWithPath: "/Users/someone")
        #expect(Kubeconfig.paths(environment: [:], home: home).map(\.path) == ["/Users/someone/.kube/config"])
        #expect(Kubeconfig.paths(environment: ["KUBECONFIG": "~/a.yaml:/etc/b.yaml"], home: home).map(\.path) == ["/Users/someone/a.yaml", "/etc/b.yaml"])
    }

    @Test func reportsMissingFiles() {
        #expect(throws: KubeconfigError.noFiles(["/nonexistent/.kube/config"])) {
            try Kubeconfig.load(environment: [:], home: URL(fileURLWithPath: "/nonexistent"))
        }
    }

    @Test func aContextWithoutAUserIsUnusable() throws {
        let config = try Kubeconfig(documents: ["contexts:\n  - name: broken\n    context: { cluster: gone, user: gone }\n"])
        #expect(throws: KubeconfigError.unusableContext("broken")) { try config.clientConfig(context: "broken") }
    }

    @Test(arguments: [("", false), (", insecure-skip-tls-verify: false", false), (", insecure-skip-tls-verify: true", true)])
    func onlyTheKubeconfigCanTurnOffCertificateChecks(setting: String, skips: Bool) throws {
        let kubeconfig = try Kubeconfig(documents: ["""
            apiVersion: v1
            kind: Config
            clusters: [{name: lab, cluster: {server: "https://lab.example"\(setting)}}]
            users: [{name: alice, user: {token: invented}}]
            contexts: [{name: lab, context: {cluster: lab, user: alice}}]
            """])
        #expect(try kubeconfig.clientConfig(context: "lab").insecureSkipTLSVerify == skips)
    }
}
