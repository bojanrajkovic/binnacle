import Foundation
import Testing
@testable import KubeKit

@Suite struct ExecTests {
    @Test func keepsStdoutAndStderrApart() {
        #expect(ExecFrame(message: Data([1]) + Data("ls\r\n".utf8)) == .output(Data("ls\r\n".utf8)))
        #expect(ExecFrame(message: Data([2]) + Data("oops".utf8)) == .errorOutput(Data("oops".utf8)))
    }

    @Test func ignoresEmptyMessagesAndChannelsOtherThanOutputAndStatus() {
        #expect(ExecFrame(message: Data()) == nil)
        #expect(ExecFrame(message: Data([0, 65])) == nil)
        #expect(ExecFrame(message: Data([4])) == nil)
        #expect(ExecFrame(message: Data([255])) == nil)
    }

    @Test func readsAZeroExitCodeFromASuccessStatus() throws {
        let message = Data([3]) + (try fixture("exec-status-success"))
        #expect(ExecFrame(message: message) == .status(.exited(code: 0)))
    }

    @Test func readsANonZeroExitCode() throws {
        let message = Data([3]) + (try fixture("exec-status-exit-code"))
        #expect(ExecFrame(message: message) == .status(.exited(code: 3)))
    }

    @Test func readsAFailureWithoutAnExitCodeAsTheStatusMessage() throws {
        let message = Data([3]) + (try fixture("exec-status-failure"))
        #expect(ExecFrame(message: message) == .status(.failed("container sidecar is not valid for pod checkout-api-7d9f8b6c4-q4tjr")))
    }

    @Test func readsAStatusThatIsNotJSONAsAFailure() {
        #expect(ExecFrame(message: Data([3]) + Data("boom".utf8)) == .status(.failed("boom")))
    }

    @Test func encodesInputOnChannelZero() {
        #expect(ExecFrame.input(Data("ls\r".utf8)) == Data([0]) + Data("ls\r".utf8))
    }

    @Test func encodesAResizeAsJSONOnChannelFour() throws {
        let message = ExecFrame.resize(columns: 120, rows: 40)
        #expect(message.first == 4)
        let size = try JSONDecoder().decode([String: Int].self, from: message.dropFirst())
        #expect(size == ["Width": 120, "Height": 40])
    }

    @Test func requestsATerminalAndAddsOneCommandItemPerArgument() {
        let query = ExecFrame.query(container: "api", command: ["sh", "-c", "exec bash"], terminal: true)
        #expect(query == [
            URLQueryItem(name: "container", value: "api"),
            URLQueryItem(name: "stdin", value: "true"),
            URLQueryItem(name: "stdout", value: "true"),
            URLQueryItem(name: "stderr", value: "false"),
            URLQueryItem(name: "tty", value: "true"),
            URLQueryItem(name: "command", value: "sh"),
            URLQueryItem(name: "command", value: "-c"),
            URLQueryItem(name: "command", value: "exec bash"),
        ])
    }

    @Test func aCommandWithoutATerminalAsksForStderr() {
        let query = ExecFrame.query(container: "api", command: ["ls"], terminal: false)
        #expect(query.contains(URLQueryItem(name: "stderr", value: "true")))
        #expect(query.contains(URLQueryItem(name: "tty", value: "false")))
    }
}

@Suite struct DemoShellTests {
    @Test func startsWithAListingAndEchoesTyping() async throws {
        let shell = DemoExecConnection(prompt: "$ ")
        #expect(try await shell.receive() == .output(Data("$ ls\r\nconfig  migrations  server  static\r\n$ ".utf8)))
        try await shell.send(ExecFrame.input(Data("pwd".utf8)))
        #expect(try await shell.receive() == .output(Data("pwd".utf8)))
        try await shell.send(ExecFrame.input(Data("\r".utf8)))
        #expect(try await shell.receive() == .output(Data("\r\n$ ".utf8)))
    }
}

/// A connection that delivers scripted frames, then waits until it's closed.
private final class ScriptedConnection: ExecConnection {
    private let frames: AsyncStream<ExecFrame>
    private let continuation: AsyncStream<ExecFrame>.Continuation

    init(_ scripted: [ExecFrame]) {
        (frames, continuation) = AsyncStream.makeStream()
        scripted.forEach { continuation.yield($0) }
    }

    func send(_ message: Data) async throws {}

    func receive() async throws -> ExecFrame? {
        for await frame in frames { return frame }
        throw CancellationError()
    }

    func close() { continuation.finish() }
}

@Suite struct ShellActivityTests {
    @Test func theShellAndProbeCommandsIncludeTheMarker() {
        #expect(ExecFrame.shell(marker: "m1") == [
            "sh", "-c", "export BINNACLE_SHELL=m1; command -v bash >/dev/null && exec bash || exec sh",
        ])
        #expect(ExecFrame.foregroundProbe(marker: "m1").last?.contains(#"grep -q "BINNACLE_SHELL=m1""#) == true)
    }

    @Test(arguments: [
        ("idle\r\n", ShellActivity.idle),
        ("busy\r\n", .busy),
        ("", .unknown),
        ("sh: grep: not found\r\n", .unknown),
    ])
    func readsTheProbeOutput(output: String, activity: ShellActivity) async {
        let probe = ScriptedConnection([.output(Data(output.utf8)), .status(.exited(code: 0))])
        #expect(await ShellActivity(reading: probe) == activity)
    }

    @Test func aProbeThatNeverFinishesIsUnknown() async {
        let probe = ScriptedConnection([])
        #expect(await ShellActivity(reading: probe, timeout: .milliseconds(50)) == .unknown)
    }
}
