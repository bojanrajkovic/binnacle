import Foundation
import Testing
@testable import KubeKit

@Suite struct ExecTests {
    @Test func decodesOutputFromStdoutAndStderr() {
        #expect(ExecFrame(message: Data([1]) + Data("ls\r\n".utf8)) == .output(Data("ls\r\n".utf8)))
        #expect(ExecFrame(message: Data([2]) + Data("oops".utf8)) == .output(Data("oops".utf8)))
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
        let query = ExecFrame.query(container: "api", command: ["sh", "-c", "exec bash"])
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
