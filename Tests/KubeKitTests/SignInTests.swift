import Foundation
import Synchronization
import Testing
@testable import KubeKit

@Suite struct SignInDecisionTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func signIn(secondsLeft: Double, refreshToken: String? = "refresh") -> SignIn {
        SignIn(token: "token", expiry: now.addingTimeInterval(secondsLeft), refreshToken: refreshToken)
    }

    @Test func aTokenThatIsStillValidIsUsed() {
        let saved = signIn(secondsLeft: 60)
        #expect(SignIn.nextStep(saved: saved, rejected: nil, now: now) == .use(saved.credential))
        #expect(SignIn.nextStep(saved: saved, rejected: .token("older"), now: now) == .use(saved.credential))
    }

    @Test func anExpiredOrRejectedTokenIsRefreshed() {
        #expect(SignIn.nextStep(saved: signIn(secondsLeft: 10), rejected: nil, now: now) == .refresh("refresh"))
        #expect(SignIn.nextStep(saved: signIn(secondsLeft: 60), rejected: .token("token"), now: now) == .refresh("refresh"))
    }

    @Test func withoutARefreshTokenTheUserSignsInAgain() {
        #expect(SignIn.nextStep(saved: nil, rejected: nil, now: now) == .signIn(.notSignedIn))
        #expect(SignIn.nextStep(saved: signIn(secondsLeft: 10, refreshToken: nil), rejected: nil, now: now) == .signIn(.expired))
        #expect(SignIn.nextStep(saved: signIn(secondsLeft: 60, refreshToken: nil), rejected: .token("token"), now: now) == .signIn(.rejected))
    }
}

@Suite struct SignInQueueTests {
    @Test func workOnOneSignInDoesNotOverlap() async throws {
        let queue = SignInQueue()
        let running = Mutex(0)
        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 1...5 {
                group.addTask {
                    try await queue.run("lab") {
                        #expect(running.withLock { $0 += 1; return $0 } == 1)
                        try await Task.sleep(for: .milliseconds(5))
                        running.withLock { $0 -= 1 }
                    }
                }
            }
            try await group.waitForAll()
        }
    }

    @Test func workRunsAfterEarlierWorkFails() async throws {
        let queue = SignInQueue()
        await #expect(throws: SignInRequired.expired) { try await queue.run("lab") { throw SignInRequired.expired } }
        #expect(try await queue.run("lab") { "token" } == "token")
    }
}

@Suite struct SignInResponseTests {
    private let issuer = URL(string: "https://id.example")!

    private func parameters(_ query: String) throws -> [String: NSString] {
        try OIDCProvider.parameters(of: try #require(URL(string: "binnacle-sign-in://done?\(query)")), state: "expected", issuer: issuer)
    }

    @Test func returnsTheCode() throws {
        #expect(try parameters("code=a%2Fb&state=expected")["code"] == "a/b")
    }

    @Test(arguments: ["code=a", "code=a&state=other", "error=access_denied&state=other", "code=a&state="])
    func aResponseWithTheWrongStateIsRejected(query: String) {
        #expect(throws: OIDCError.wrongState) { try parameters(query) }
    }

    @Test func theProvidersErrorIsReported() {
        #expect(throws: OIDCError.refused(host: "id.example", code: "access_denied", reason: "Not in the group")) {
            try parameters("error=access_denied&error_description=Not+in+the+group&state=expected")
        }
    }

    @Test(arguments: [
        ("GET /?code=a%2Fb&state=s HTTP/1.1", "", "binnacle-sign-in://done?code=a%2Fb&state=s"),
        ("GET /callback?code=a HTTP/1.1", "/callback", "binnacle-sign-in://done?code=a"),
    ])
    func theProvidersRedirectIsSentToTheApp(line: String, path: String, location: String) {
        #expect(RedirectListener.response(to: line, path: path).contains("Location: \(location)\r\n"))
    }

    @Test(arguments: ["GET /favicon.ico HTTP/1.1", "POST /callback HTTP/1.1", "GET /callback/other?code=a HTTP/1.1", "nonsense", ""])
    func otherRequestsReturn404(line: String) {
        #expect(RedirectListener.response(to: line, path: "/callback").hasPrefix("HTTP/1.1 404"))
    }
}

@Suite struct RedirectListenerTests {
    @Test func aRestartedListenerStillReceivesTheRedirect() async throws {
        let listener = try await RedirectListener(redirects: (41800...41809).compactMap { URL(string: "http://localhost:\($0)") })
        defer { listener.stop() }
        for _ in 1...3 {
            try await listener.restart()
            let missing = listener.redirect.appending(path: "favicon.ico")
            let (_, response) = try await URLSession(configuration: .ephemeral).data(from: missing)
            #expect((response as? HTTPURLResponse)?.statusCode == 404)
        }
    }

    @Test func aStoppedListenerDoesNotRestart() async throws {
        let listener = try await RedirectListener(redirects: (41810...41819).compactMap { URL(string: "http://localhost:\($0)") })
        listener.stop()
        try await listener.restart()
        await #expect(throws: URLError.self) { try await URLSession(configuration: .ephemeral).data(from: listener.redirect) }
    }
}

@Suite struct SignInStoreTests {
    @Test func removesOnlyUnusedSignIns() throws {
        let kubeconfig = try Kubeconfig(documents: ["""
            apiVersion: v1
            kind: Config
            clusters: [{name: lab, cluster: {server: "https://lab.example"}}]
            users: [{name: alice, user: {exec: {apiVersion: v1, command: kubelogin, args: [get-token, "--oidc-issuer-url=https://id.example", --oidc-client-id=lab]}}}]
            contexts: [{name: lab, context: {cluster: lab, user: alice}}]
            """])
        let used = try #require(try kubeconfig.oidcSettings(context: "lab")).signInName
        let removed = Mutex<[String]>([])
        let store = SignInStore(
            read: { _ in nil }, write: { _, _ in }, remove: { name in removed.withLock { $0.append(name) } }, names: { [used, "old"] })
        try store.removeUnused(by: [kubeconfig])
        #expect(removed.withLock { $0 } == ["old"])
    }
}
