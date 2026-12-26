import Foundation
import Testing
@testable import KubeKit

@Suite struct ObjectTests {
    let pod: JSONValue

    init() throws {
        pod = try JSONValue(json: Data(DemoCluster.objectJSON(name: "checkout-api-7d9f8b6c4-q4tjr", kind: "Pod").utf8))
    }

    @Test func missingKeysReadAsNull() {
        #expect(pod.metadata.name.string == "checkout-api-7d9f8b6c4-q4tjr")
        #expect(pod.spec.nope.deeper.string == nil)
        #expect(pod.spec.nope.array.isEmpty)
    }

    @Test func podInfoListsContainersPortsAndReadiness() {
        let info = PodInfo(object: pod)
        #expect(info.containers == ["api", "envoy"])
        #expect(info.ports.map(\.number) == [8080, 9901])
        #expect(info.ready == false)
    }

    @Test func selectorComesFromMatchLabelsOrPlainLabels() throws {
        let deployment = try JSONValue(json: Data(DemoCluster.objectJSON(name: "checkout-api", kind: "Deployment").utf8))
        #expect(podSelector(for: deployment) == "app=checkout-api")
        let service = try JSONValue(json: Data(#"{"spec":{"selector":{"app":"ledger","tier":"db"}}}"#.utf8))
        #expect(podSelector(for: service) == "app=ledger,tier=db")
        #expect(podSelector(for: try JSONValue(json: Data(#"{"spec":{}}"#.utf8))) == nil)
    }

    @Test func selectorIncludesMatchExpressions() throws {
        let mixed = try JSONValue(json: Data(#"""
            {"spec":{"selector":{"matchLabels":{"app":"ledger"},"matchExpressions":[
              {"key":"env","operator":"In","values":["prod","staging"]},
              {"key":"tier","operator":"NotIn","values":["cache"]},
              {"key":"shard","operator":"Exists"},
              {"key":"canary","operator":"DoesNotExist"}]}}}
            """#.utf8))
        #expect(podSelector(for: mixed) == "app=ledger,env in (prod,staging),tier notin (cache),shard,!canary")

        let expressionsOnly = try JSONValue(json: Data(#"{"spec":{"selector":{"matchExpressions":[{"key":"app","operator":"In","values":["ledger"]}]}}}"#.utf8))
        #expect(podSelector(for: expressionsOnly) == "app in (ledger)")
    }

    @Test func descriptionHasTheSectionsAPersonChecksFirst() throws {
        let description = ObjectDescription(object: pod)
        #expect(description.sections.map(\.title) == ["Overview", "Spec", "Status", "Labels", "Annotations", "Conditions", "Containers"])
        let overview = try #require(description.sections.first)
        #expect(overview.rows.contains(.init(label: "Owner", value: "ReplicaSet/checkout-api-7d9f8b6c4")))
        #expect(!overview.rows.contains { $0.label == "phase" })
        #expect(description.sections[2].rows.contains(.init(label: "phase", value: "Running")))
        let containers = try #require(description.sections.last)
        #expect(containers.rows[0].value == "registry.example.com/checkout-api:4f1c2ab · waiting: CrashLoopBackOff · 17 restarts")
        let conditions = description.sections[5]
        #expect(conditions.rows[0].value == "False · ContainersNotReady · containers with unready status: [api]")
    }

    @Test func servicePortsResolveNamedTargets() throws {
        let service = try JSONValue(json: Data(DemoCluster.objectJSON(name: "checkout-api", kind: "Service").utf8))
        let ports = ServicePort.ports(ofService: service)
        let info = PodInfo(object: pod)
        #expect(ports.map(\.port) == [80, 9901])
        #expect(ports[0].containerPort(in: info) == 8080)
        #expect(ports[1].containerPort(in: info) == 9901)
        #expect(ServicePort(name: nil, port: 1, target: .named("missing")).containerPort(in: info) == nil)
    }

    @Test func stripsManagedFieldsAndKeepsTheRest() {
        let yaml = """
            apiVersion: v1
            metadata:
              labels:
                app: web
              managedFields:
              - apiVersion: v1
                manager: kubelet
                fieldsV1:
                  f:status: {}
              - manager: kubectl
              name: web-0
            spec:
              nodeName: n1
            """
        #expect(strippingManagedFields(fromYAML: yaml) == """
            apiVersion: v1
            metadata:
              labels:
                app: web
              name: web-0
            spec:
              nodeName: n1
            """)
    }

    @Test func managedFieldsOutsideMetadataStay() {
        let yaml = "metadata:\n  managedFields:\n  - manager: x\n  name: a\nspec:\n  managedFields:\n  - size"
        #expect(strippingManagedFields(fromYAML: yaml) == "metadata:\n  name: a\nspec:\n  managedFields:\n  - size")
    }

    @Test func managedFieldsAsTheLastMetadataKey() {
        let yaml = "metadata:\n  name: a\n  managedFields:\n  - manager: x\nspec:\n  a: 1"
        #expect(strippingManagedFields(fromYAML: yaml) == "metadata:\n  name: a\nspec:\n  a: 1")
    }

    @Test func aDraftWithAMissingOrChangedVersionIsRejected() throws {
        let original = "metadata:\n  name: web\n  resourceVersion: \"41\"\nspec:\n  replicas: 1\n"
        try checkResourceVersion(ofDraft: original.replacing("replicas: 1", with: "replicas: 2"), matches: original)
        // The version parses to the same string with or without quotes.
        try checkResourceVersion(ofDraft: original.replacing("\"41\"", with: "41"), matches: original)
        for draft in [original.replacing("  resourceVersion: \"41\"\n", with: ""), original.replacing("41", with: "42")] {
            #expect(throws: DraftError.versionChanged(expected: "41")) { try checkResourceVersion(ofDraft: draft, matches: original) }
        }
        #expect(throws: DraftError.self) { try checkResourceVersion(ofDraft: "metadata: [", matches: original) }
    }

    @Test func replacingTheVersionKeepsTheRestOfTheDraft() {
        let draft = "metadata:\n  resourceVersion: '41'\n  name: web # mine\nspec: {replicas: 2}\n"
        #expect(replacingResourceVersion(inYAML: draft, with: "57") == "metadata:\n  resourceVersion: \"57\"\n  name: web # mine\nspec: {replicas: 2}\n")
        #expect(replacingResourceVersion(inYAML: "metadata: {resourceVersion: '41'}\n", with: "57") == nil)
        // An Event names another object's version before its own.
        #expect(replacingResourceVersion(inYAML: "involvedObject:\n  resourceVersion: '9'\nmetadata:\n  resourceVersion: '41'\n", with: "57")
            == "involvedObject:\n  resourceVersion: '9'\nmetadata:\n  resourceVersion: \"57\"\n")
    }

    @Test func statusAndVersionAloneDoNotMakeObjectsDiffer() throws {
        let old = "metadata:\n  name: web\n  resourceVersion: \"41\"\nspec:\n  replicas: 1\nstatus:\n  readyReplicas: 0\n"
        let rolling = old.replacing("41", with: "42").replacing("readyReplicas: 0", with: "readyReplicas: 1")
        #expect(try !differsOutsideStatus(old, rolling))
        #expect(try differsOutsideStatus(old, rolling.replacing(" replicas: 1", with: " replicas: 2")))
    }

    @Test func patchBodies() throws {
        let restart = try JSONValue(json: Patch.restart(at: Date(timeIntervalSince1970: 0)))
        #expect(restart.spec.template.metadata.annotations["kubectl.kubernetes.io/restartedAt"].string == "1970-01-01T00:00:00Z")
        #expect(String(decoding: Patch.scale(replicas: 3), as: UTF8.self) == #"{"spec":{"replicas":3}}"#)
        #expect(String(decoding: Patch.scale(replicas: -2), as: UTF8.self) == #"{"spec":{"replicas":0}}"#)
    }
}

@Suite struct LogTests {
    @Test func splitsTimestampFromText() {
        let (timestamp, text) = LogLine.split("2026-03-14T14:02:27.901337Z ERROR password authentication failed")
        #expect(timestamp == "2026-03-14T14:02:27.901337Z")
        #expect(text == "ERROR password authentication failed")
        #expect(LogLine.split("no timestamp here").timestamp == "")
        #expect(LogLine.split("").text == "")
    }

    @Test func clockIsTheTimeOfDay() {
        #expect(LogLine(id: 0, pod: "p", container: "c", timestamp: "2026-03-14T14:02:27.901337Z", text: "x").clock == "14:02:27")
    }

    @Test(arguments: [
        ("ERROR password authentication failed", LogLevel.error), ("level=warn msg=slow", .warning),
        ("FATAL cannot start", .error), ("INFO starting", .normal), ("panic: runtime error", .error),
    ])
    func guessesLevels(line: String, level: LogLevel) {
        #expect(LogLevel(line: line) == level)
    }

    @Test func bufferDropsOldLinesPastCapacity() {
        var buffer = LogBuffer(capacity: 100)
        for index in 0..<250 { buffer.append(raw: "2026-03-14T14:02:27Z line \(index)", pod: "p", container: "c") }
        #expect(buffer.lines.count <= 110)
        #expect(buffer.lines.last?.text == "line 249")
        #expect(buffer.dropped + buffer.lines.count == 250)
        #expect(Set(buffer.lines.map(\.id)).count == buffer.lines.count)
    }

    @Test func filterMatchesRegexOrPlainText() {
        var buffer = LogBuffer()
        for line in DemoCluster.logLines { buffer.append(raw: line, pod: "p", container: "c") }
        #expect(buffer.filtered(by: "retry [23]/3").count == 2)
        #expect(buffer.filtered(by: "warn").count == 4)
        #expect(buffer.filtered(by: "retry (").isEmpty)
        #expect(buffer.filtered(by: "").count == 9)
    }

    @Test func previousLogsAreNotFollowed() {
        let names = LogOptions(container: "api", previous: true, follow: true).query.map(\.name)
        #expect(names.contains("previous") && !names.contains("follow"))
        #expect(LogOptions().query.contains(URLQueryItem(name: "follow", value: "true")))
    }
}

@Suite struct PortForwardFrameTests {
    @Test func firstMessageOnEachChannelIsThePortAnnouncement() {
        var decoder = PortForwardFrame.Decoder()
        #expect(decoder.decode(Data([0, 0x39, 0x30])) == .opened(channel: 0))
        #expect(decoder.decode(Data([1, 0x39, 0x30])) == .opened(channel: 1))
        #expect(decoder.decode(Data([0]) + Data("HTTP/1.0 200 OK".utf8)) == .data(Data("HTTP/1.0 200 OK".utf8)))
        #expect(decoder.decode(Data([1]) + Data("connection refused".utf8)) == .error("connection refused"))
    }

    @Test func dataThatLooksLikeAPortIsStillDataOnceOpened() {
        var decoder = PortForwardFrame.Decoder()
        _ = decoder.decode(Data([0, 0x50, 0x00]))
        #expect(decoder.decode(Data([0, 0x50, 0x00])) == .data(Data([0x50, 0x00])))
    }

    @Test func ignoresEmptyMessagesAndUnknownChannels() {
        var decoder = PortForwardFrame.Decoder()
        #expect(decoder.decode(Data()) == nil)
        #expect(decoder.decode(Data([7, 1, 2])) == nil)
    }

    @Test func encodePrefixesTheDataChannel() {
        #expect(PortForwardFrame.encode(Data([1, 2, 3])) == Data([0, 1, 2, 3]))
    }
}
