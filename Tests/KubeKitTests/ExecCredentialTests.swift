import Foundation
import Testing
@testable import KubeKit

struct ExecCredentialTests {
    @Test func decodesATokenFromV1() throws {
        let json = """
            {"kind":"ExecCredential","apiVersion":"client.authentication.k8s.io/v1","spec":{"interactive":false},
             "status":{"expirationTimestamp":"2026-12-06T20:18:37Z","token":"eyJ.abc"}}
            """
        let credential = try ExecCredential(json: Data(json.utf8))
        #expect(credential.secret == .token("eyJ.abc"))
        #expect(credential.expiry == Date(timeIntervalSince1970: 1_796_588_317))
    }

    @Test func decodesATokenFromV1beta1WithFractionalSecondsAndNoSpec() throws {
        let json = """
            {"kind":"ExecCredential","apiVersion":"client.authentication.k8s.io/v1beta1",
             "status":{"expirationTimestamp":"2026-12-06T20:18:37.250Z","token":"aws-token"}}
            """
        let credential = try ExecCredential(json: Data(json.utf8))
        #expect(credential.secret == .token("aws-token"))
        #expect(credential.expiry == Date(timeIntervalSince1970: 1_796_588_317.25))
    }

    @Test func aCredentialWithoutAnExpiryNeverNeedsRefreshing() throws {
        let json = #"{"apiVersion":"client.authentication.k8s.io/v1","kind":"ExecCredential","status":{"token":"t"}}"#
        let credential = try ExecCredential(json: Data(json.utf8))
        #expect(credential.expiry == nil)
        #expect(!credential.needsRefresh(now: .distantFuture))
    }

    @Test func decodesAClientCertificate() throws {
        let json = """
            {"apiVersion":"client.authentication.k8s.io/v1","kind":"ExecCredential",
             "status":{"clientCertificateData":"-----BEGIN CERTIFICATE-----","clientKeyData":"-----BEGIN PRIVATE KEY-----"}}
            """
        let credential = try ExecCredential(json: Data(json.utf8))
        #expect(credential.secret == .certificate(certificate: "-----BEGIN CERTIFICATE-----", key: "-----BEGIN PRIVATE KEY-----"))
    }

    @Test(arguments: [
        #"{"apiVersion":"client.authentication.k8s.io/v1","kind":"ExecCredential","status":{}}"#,
        #"{"apiVersion":"client.authentication.k8s.io/v1","kind":"ExecCredential","status":{"clientCertificateData":"c"}}"#,
        #"{"apiVersion":"client.authentication.k8s.io/v1","kind":"ExecCredential"}"#,
        "Please log in at https://example.test",
    ])
    func outputWithoutACredentialThrows(_ output: String) {
        #expect(throws: ExecPluginError.self) { try ExecCredential(json: Data(output.utf8)) }
    }

    @Test(arguments: [
        (secondsLeft: 3600.0, refresh: false),
        (secondsLeft: 31, refresh: false),
        (secondsLeft: 30, refresh: true),
        (secondsLeft: 0, refresh: true),
        (secondsLeft: -60, refresh: true),
    ])
    func refreshesThirtySecondsBeforeExpiry(secondsLeft: Double, refresh: Bool) {
        let now = Date(timeIntervalSince1970: 1_000_000)
        let credential = ExecCredential(secret: .token("t"), expiry: now.addingTimeInterval(secondsLeft))
        #expect(credential.needsRefresh(now: now) == refresh)
    }
}

struct ExecPluginTests {
    private let plugin = ExecPlugin(
        command: "kubelogin", arguments: ["get-token"], environment: ["AWS_PROFILE": "dev"],
        apiVersion: "client.authentication.k8s.io/v1", installHint: nil)

    @Test func resolvesABareCommandOnThePath() {
        let found = ExecPlugin.resolve("kubelogin", path: "/usr/bin:/opt/homebrew/bin:/Users/me/.local/bin") {
            $0 == "/opt/homebrew/bin/kubelogin" || $0 == "/Users/me/.local/bin/kubelogin"
        }
        #expect(found == "/opt/homebrew/bin/kubelogin")
    }

    @Test func usesACommandWithASlashAsItIs() {
        #expect(ExecPlugin.resolve("/opt/tools/kubelogin", path: "/usr/bin") { _ in true } == "/opt/tools/kubelogin")
        #expect(ExecPlugin.resolve("/opt/tools/kubelogin", path: "/usr/bin") { _ in false } == nil)
    }

    @Test func aCommandMissingFromThePathResolvesToNil() {
        #expect(ExecPlugin.resolve("kubelogin", path: "/usr/bin:/bin") { _ in false } == nil)
    }

    @Test func environmentIncludesPathKubeconfigEnvAndExecInfo() throws {
        let environment = plugin.environment(base: ["HOME": "/Users/me", "PATH": "/usr/bin", "AWS_PROFILE": "prod"], path: "/opt/homebrew/bin:/usr/bin")
        #expect(environment["HOME"] == "/Users/me")
        #expect(environment["PATH"] == "/opt/homebrew/bin:/usr/bin")
        #expect(environment["AWS_PROFILE"] == "dev")
        let info = try JSONSerialization.jsonObject(with: Data(try #require(environment["KUBERNETES_EXEC_INFO"]).utf8)) as? [String: Any]
        #expect(info?["apiVersion"] as? String == "client.authentication.k8s.io/v1")
        #expect(info?["kind"] as? String == "ExecCredential")
        #expect((info?["spec"] as? [String: Any])?["interactive"] as? Bool == false)
    }

    @Test func findsThePathBetweenMarkersInNoisyShellOutput() {
        let output = "Welcome to zsh!\n\u{1b}]7;file://mac\u{07}__BINNACLE_PATH__/opt/homebrew/bin:/usr/bin__BINNACLE_PATH__\nbye"
        #expect(LoginPath.extract(from: output) == "/opt/homebrew/bin:/usr/bin")
        #expect(LoginPath.extract(from: "no markers here") == nil)
        #expect(LoginPath.extract(from: "__BINNACLE_PATH____BINNACLE_PATH__") == nil)
    }
}

/// Runs small shell scripts as exec plugins.
struct ExecPluginRunTests {
    private func script(_ body: String) throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appending(path: "binnacle-exec-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appending(path: "plugin")
        try ("#!/bin/sh\n" + body).write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
        return file
    }

    private func plugin(_ file: URL, environment: [String: String] = [:], installHint: String? = nil) -> ExecPlugin {
        ExecPlugin(
            command: "plugin", arguments: ["one", "two words"], environment: environment,
            apiVersion: "client.authentication.k8s.io/v1", installHint: installHint)
    }

    @Test func runsTheCommandFoundOnThePathWithItsArgumentsAndEnvironment() async throws {
        let file = try script("""
            printf '{"apiVersion":"client.authentication.k8s.io/v1","kind":"ExecCredential","status":{"token":"%s|%s|%s"}}' "$1" "$2" "$TEAM"
            """)
        let credential = try await plugin(file, environment: ["TEAM": "infra"])
            .run(path: file.deletingLastPathComponent().path + ":/usr/bin:/bin", base: [:])
        #expect(credential.secret == .token("one|two words|infra"))
    }

    @Test func aMissingCommandErrorIncludesTheInstallHint() async throws {
        let file = try script("exit 0")
        let missing = ExecPlugin(command: "no-such-plugin", arguments: [], environment: [:], apiVersion: "v1", installHint: "brew install it")
        await #expect(throws: ExecPluginError.notFound("no-such-plugin", installHint: "brew install it")) {
            try await missing.run(path: file.deletingLastPathComponent().path + ":/usr/bin:/bin", base: [:])
        }
    }

    @Test func aFailingCommandReportsItsExitStatusAndStandardError() async throws {
        let file = try script("echo 'error: refresh token expired' >&2\nexit 3")
        await #expect(throws: ExecPluginError.failed("plugin", status: 3, message: "error: refresh token expired")) {
            try await plugin(file).run(path: file.deletingLastPathComponent().path + ":/usr/bin:/bin", base: [:])
        }
    }

    @Test func aCommandThatHangsTimesOut() async throws {
        let file = try script("exec sleep 30")
        await #expect(throws: ExecPluginError.timedOut("plugin")) {
            try await plugin(file).run(path: file.deletingLastPathComponent().path + ":/usr/bin:/bin", base: [:], timeout: .milliseconds(300))
        }
    }

    @Test func readsOutputLargerThanAPipeBuffer() async throws {
        // The plugin prints a 150 KB token. A pipe buffers 64 KB before the writer blocks.
        let file = try script("""
            token=$(head -c 150000 /dev/zero | tr '\\0' 'a')
            printf '{"apiVersion":"client.authentication.k8s.io/v1","kind":"ExecCredential","status":{"token":"%s"}}' "$token"
            """)
        let credential = try await plugin(file).run(path: file.deletingLastPathComponent().path + ":/usr/bin:/bin", base: [:])
        guard case .token(let token) = credential.secret else { Issue.record("expected a token"); return }
        #expect(token.count == 150_000)
    }
}

struct CredentialsTests {
    @Test func runsThePluginOnceForConcurrentCallersAndAgainAfterExpiry() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "binnacle-exec-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let counter = directory.appending(path: "runs")
        let file = directory.appending(path: "plugin")
        // Each run appends a line to the counter file and returns a token that expired a minute ago.
        try """
            #!/bin/sh
            echo run >> '\(counter.path)'
            sleep 0.2
            printf '{"apiVersion":"client.authentication.k8s.io/v1","kind":"ExecCredential","status":{"token":"t","expirationTimestamp":"2000-01-01T00:00:00Z"}}'
            """.write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
        let plugin = ExecPlugin(command: "plugin", arguments: [], environment: [:], apiVersion: "client.authentication.k8s.io/v1", installHint: nil)
        let credentials = Credentials(plugin: plugin, path: { directory.path + ":/usr/bin:/bin" })

        async let first = credentials.current()
        async let second = credentials.current()
        _ = try await (first, second)
        #expect(try String(contentsOf: counter, encoding: .utf8).split(separator: "\n").count == 1)

        _ = try await credentials.current()
        #expect(try String(contentsOf: counter, encoding: .utf8).split(separator: "\n").count == 2)
    }

    @Test func rejectingAnOlderTokenKeepsTheCurrentOne() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "binnacle-exec-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let counter = directory.appending(path: "runs")
        let file = directory.appending(path: "plugin")
        // Each run returns a token named for how many times the plugin has run.
        try """
            #!/bin/sh
            echo run >> '\(counter.path)'
            printf '{"apiVersion":"client.authentication.k8s.io/v1","kind":"ExecCredential","status":{"token":"%s"}}' "$(wc -l < '\(counter.path)' | tr -d ' ')"
            """.write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
        let plugin = ExecPlugin(command: "plugin", arguments: [], environment: [:], apiVersion: "client.authentication.k8s.io/v1", installHint: nil)
        let credentials = Credentials(plugin: plugin, path: { directory.path + ":/usr/bin:/bin" })

        #expect(try await credentials.current().secret == .token("1"))
        await credentials.reject(.token("0"))
        #expect(try await credentials.current().secret == .token("1"))
        await credentials.reject(.token("1"))
        #expect(try await credentials.current().secret == .token("2"))
    }
}
