import Foundation
import Synchronization
import Testing
@testable import KubeKit

/// Runs a command on this Mac the way a container would, so the scripts are tested without a cluster.
private final class LocalConnection: ExecConnection, @unchecked Sendable {
    private let process = Process()
    private let input = Pipe()
    private let frames: AsyncStream<ExecFrame>
    private let continuation: AsyncStream<ExecFrame>.Continuation
    /// The number of input bytes after which the connection fails, as if the network dropped.
    private let inputLimit: Int?
    private let sent = Mutex(0)

    struct Dropped: Error {}

    init(_ command: [String], inputLimit: Int?) throws {
        self.inputLimit = inputLimit
        let output = Pipe(), errors = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = command
        process.standardInput = input
        process.standardOutput = output
        process.standardError = errors
        // Without this, writing after the command exits kills the test process.
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        let (frames, continuation) = AsyncStream.makeStream(of: ExecFrame.self)
        self.frames = frames
        self.continuation = continuation
        try process.run()
        let process = process
        Thread.detachNewThread {
            // `read(upToCount:)` would hold short output back until the command exits.
            while case let data = output.fileHandleForReading.availableData, !data.isEmpty {
                continuation.yield(.output(data))
            }
            let message = errors.fileHandleForReading.readDataToEndOfFile()
            if !message.isEmpty { continuation.yield(.errorOutput(message)) }
            process.waitUntilExit()
            continuation.yield(.status(.exited(code: Int(process.terminationStatus))))
        }
    }

    func send(_ message: Data) async throws {
        let total = sent.withLock { $0 += message.count - 1; return $0 }
        if let inputLimit, total > inputLimit { throw Dropped() }
        // The server discards input that arrives after the command exits.
        try? input.fileHandleForWriting.write(contentsOf: message.dropFirst())
    }

    func receive() async throws -> ExecFrame? {
        if let inputLimit, sent.withLock({ $0 }) > inputLimit { throw Dropped() }
        for await frame in frames { return frame }
        throw CancellationError()
    }

    func close() {
        // Finish the stream first. Closing the input makes the command exit, and `receive()` could
        // then return the exit status after a timeout.
        continuation.finish()
        try? input.fileHandleForWriting.close()
    }

    func waitUntilExit() { process.waitUntilExit() }
}

private func local(inputLimit: Int? = nil) -> ContainerFiles {
    ContainerFiles { try LocalConnection($0, inputLimit: inputLimit) }
}

/// A folder that's deleted when the test ends.
private final class Scratch {
    let url = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appending(path: "binnacle-tests-\(UUID().uuidString)")
    init() throws { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
    deinit { try? FileManager.default.removeItem(at: url) }

    func write(_ name: String, _ data: Data) throws -> URL {
        let file = url.appending(path: name)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: file)
        return file
    }

    func names(_ folder: String = "") throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: url.appending(path: folder).path).sorted()
    }
}

/// Bytes that a terminal would change, in more than one 64 KB message.
private let binary = Data((0..<200_000).map { UInt8(truncatingIfNeeded: $0 &* 31) }) + Data("\r\n\n\0\u{4}".utf8)

@Suite struct FileTransferTests {
    @Test func listsNamesThatHoldAnyCharacter() async throws {
        let scratch = try Scratch()
        let names = ["a b", "-dash", ".hidden", "new\nline", "$(id)", "10", "9"]
        for name in names { _ = try scratch.write(name, Data()) }
        try FileManager.default.createDirectory(at: scratch.url.appending(path: "folder"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: scratch.url.appending(path: "broken").path, withDestinationPath: "/nowhere")

        let listing = try await local().list(scratch.url.path + "/")
        #expect(Set(listing.entries.map(\.name)) == Set(names + ["folder", "broken"]))
        #expect(listing.entries.filter(\.isFolder).map(\.name) == ["folder"])
        #expect(listing.entries.map(\.name).filter { ["9", "10"].contains($0) } == ["9", "10"])
        #expect(listing.path.hasSuffix(scratch.url.path))
    }

    @Test func aMissingFolderReportsTheShellsMessage() async throws {
        let error = await #expect(throws: FileTransferError.self) { try await local().list("/nope") }
        #expect(error?.localizedDescription.contains("/nope") == true)
    }

    @Test func aContainerThatNeverAnswersTimesOut() async {
        let files = ContainerFiles { _ in try LocalConnection(["cat"], inputLimit: nil) }
        await #expect(throws: FileTransferError.timedOut) { try await files.list("/", timeout: .milliseconds(50)) }
    }

    @Test func aFileKeepsEveryByteInBothDirections() async throws {
        let scratch = try Scratch()
        let source = try scratch.write("source", binary)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: source.path)
        let remote = scratch.url.appending(path: "a remote; file")
        try await local().upload(source, to: remote.path) { _ in }
        #expect(try Data(contentsOf: remote) == binary)
        #expect(try FileManager.default.attributesOfItem(atPath: remote.path)[.posixPermissions] as? Int == 0o755)

        let back = scratch.url.appending(path: "back")
        #expect(try await local().download(remote.path, to: back) { _ in } == nil)
        #expect(try Data(contentsOf: back) == binary)
        #expect(try scratch.names() == ["a remote; file", "back", "source"])
    }

    /// `KindTests` uploads an empty file, because macOS's `head` rejects `-c 0`.
    @Test func anEmptyFileDownloads() async throws {
        let scratch = try Scratch()
        let remote = try scratch.write("remote", Data()), back = scratch.url.appending(path: "back")
        _ = try await local().download(remote.path, to: back) { _ in }
        #expect(try Data(contentsOf: back).isEmpty)
    }

    @Test func replacingAFileKeepsItsMode() async throws {
        let scratch = try Scratch()
        let remote = try scratch.write("remote", Data("old".utf8))
        try FileManager.default.setAttributes([.posixPermissions: 0o640], ofItemAtPath: remote.path)
        try await local().upload(try scratch.write("source", binary), to: remote.path) { _ in }
        #expect(try Data(contentsOf: remote) == binary)
        #expect(try FileManager.default.attributesOfItem(atPath: remote.path)[.posixPermissions] as? Int == 0o640)
    }

    @Test func aDroppedUploadLeavesTheOldFileAndNoTemporaryFile() async throws {
        let scratch = try Scratch()
        let source = try scratch.write("source", binary)
        let remote = try scratch.write("remote/file", Data("old".utf8))
        let connection = Mutex<LocalConnection?>(nil)
        let files = ContainerFiles { command in
            let opened = try LocalConnection(command, inputLimit: 70_000)
            connection.withLock { $0 = opened }
            return opened
        }
        await #expect(throws: (any Error).self) { try await files.upload(source, to: remote.path) { _ in } }
        connection.withLock { $0 }?.waitUntilExit()
        #expect(try Data(contentsOf: remote) == Data("old".utf8))
        #expect(try scratch.names("remote") == ["file"])
    }

    @Test func aFolderMergesIntoAnExistingFolder() async throws {
        let scratch = try Scratch()
        let long = String(repeating: "n", count: 150)
        _ = try scratch.write("source/shared", Data("new".utf8))
        _ = try scratch.write("source/é/-dash \(long)", binary)
        _ = try scratch.write("remote/shared", Data("old".utf8))
        _ = try scratch.write("remote/kept", Data("kept".utf8))
        let remote = scratch.url.appending(path: "remote")
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: remote.path)

        try await local().upload(scratch.url.appending(path: "source"), to: remote.path) { _ in }
        #expect(try Data(contentsOf: remote.appending(path: "shared")) == Data("new".utf8))
        #expect(try scratch.names("remote").count == 3)
        #expect(try FileManager.default.attributesOfItem(atPath: remote.path)[.posixPermissions] as? Int == 0o700)

        let back = scratch.url.appending(path: "back")
        #expect(try await local().download(remote.path, to: back) { _ in } == nil)
        #expect(try Data(contentsOf: back.appending(path: "é/-dash \(long)")) == binary)
        #expect(try Data(contentsOf: back.appending(path: "kept")) == Data("kept".utf8))
    }

    @Test func anEmptyFolderUploads() async throws {
        let scratch = try Scratch()
        let source = scratch.url.appending(path: "source")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try await local().upload(source, to: scratch.url.appending(path: "remote").path) { _ in }
        #expect(try scratch.names("remote").isEmpty)
    }

    @Test func aFailedDownloadLeavesNothingOnTheMac() async throws {
        let scratch = try Scratch()
        let destination = scratch.url.appending(path: "copy")
        await #expect(throws: FileTransferError.self) { try await local().download("/nope", to: destination) { _ in } }
        #expect(try scratch.names().isEmpty)
    }

    @Test func aFileThatEndsEarlyIsIncomplete() async throws {
        let scratch = try Scratch()
        let files = ContainerFiles { _ in try LocalConnection(["printf", "f10\\nabc"], inputLimit: nil) }
        await #expect(throws: FileTransferError.incomplete(received: 3, expected: 10)) {
            try await files.download("/file", to: scratch.url.appending(path: "copy")) { _ in }
        }
        #expect(try scratch.names().isEmpty)
    }

    /// The script keeps reading after it fails, so its exit status never arrives. Binnacle must act on
    /// the exit code that the script prints.
    @Test func anUploadThatFailsEarlyDoesNotWaitForAStatus() async throws {
        let scratch = try Scratch()
        let source = try scratch.write("source", binary)
        let started = ContinuousClock.now
        let error = await #expect(throws: FileTransferError.self) { try await local().upload(source, to: "/nope/file") { _ in } }
        #expect(error?.localizedDescription.contains("/nope/") == true)
        #expect(ContinuousClock.now - started < .seconds(4))
    }

    @Test func findsNamesThatTheMacTreatsAsTheSame() {
        #expect(MacTar.collision(in: ["./", "./a", "./A"], ignoringCase: true)?.1 == "./A")
        #expect(MacTar.collision(in: ["./a", "./A"], ignoringCase: false) == nil)
        #expect(MacTar.collision(in: ["./caf\u{e9}", "./cafe\u{301}"], ignoringCase: false) != nil)
        #expect(MacTar.collision(in: ["./a", "./b/a"], ignoringCase: true) == nil)
    }

    @Test func listingAnUnreadableFolderReportsPermissionDenied() async throws {
        let scratch = try Scratch()
        let folder = scratch.url.appending(path: "closed")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o311])
        let error = await #expect(throws: FileTransferError.self) { try await local().list(folder.path) }
        #expect(error?.localizedDescription.contains("Permission denied") == true)
    }

    @Test func readsAnExitReportOnlyOnceItIsComplete() {
        #expect(FileScript.exitReport(in: "oops\nbinnacle-exit 1") == nil)
        let report = FileScript.exitReport(in: "oops\nbinnacle-exit 12\n")
        #expect(report?.code == 12 && report?.messages == "oops\n")
    }

    @Test func aPathCannotRunACommand() async throws {
        let scratch = try Scratch()
        let marker = scratch.url.appending(path: "ran").path
        #expect(try await local().kind(of: "$(touch \(marker))") == .missing)
        #expect(try await local().kind(of: "\"; touch \(marker); \"") == .missing)
        #expect(try scratch.names().isEmpty)
    }

    @Test(arguments: [
        ("f42", DownloadHeader.file(size: 42)), ("f0", .file(size: nil)), ("f", .file(size: nil)), ("d", .folder),
    ])
    func readsTheDownloadHeader(line: String, header: DownloadHeader) throws {
        #expect(try DownloadHeader(line: Data(line.utf8)) == header)
    }

    @Test(arguments: [
        ("/app/co", "/app/", "co", "/app/co"), ("/app/", "/app/", "", "/app"), ("/", "/", "", "/"),
        ("conf/x", "/srv/conf/", "x", "/srv/conf/x"), ("", "/srv/", "", "/srv"),
    ])
    func splitsATypedPath(text: String, folder: String, name: String, full: String) {
        let path = TypedPath(text, workingDirectory: "/srv")
        #expect(path.folder == folder && path.name == name && path.full == full)
    }
}

@Suite struct DownloadCaveatTests {
    static let changed = "tar: ./big: file changed as we read it\n"

    @Test func aCleanExitHasNoCaveat() throws {
        #expect(try DownloadCaveat.check(.exited(code: 0), errors: "tar: ./socket: socket ignored") == nil)
    }

    @Test func changedFilesAreCounted() throws {
        #expect(try DownloadCaveat.check(.exited(code: 1), errors: Self.changed + "tar: ./a b: file changed as we read it") == .changed(2))
    }

    @Test func listsShrunkenAndRemovedFiles() throws {
        let errors = Self.changed + "tar: ./logs/big: File shrank by 37039104 bytes; padding with zeros\ntar: ./x: File removed before we read it\n"
        #expect(try DownloadCaveat.check(.exited(code: 1), errors: errors) == .damaged(["logs/big", "x"]))
    }

    @Test(arguments: [
        (ExecStatus.exited(code: 1), "tar: short read"),
        (.exited(code: 1), changed + "tar: short read"),
        (.exited(code: 1), ""),
        (.exited(code: 2), changed),
        (.exited(code: 137), ""),
        (.failed("container not found"), ""),
    ])
    func otherExitCodesAndMessagesFail(status: ExecStatus, errors: String) {
        #expect(throws: FileTransferError.self) { try DownloadCaveat.check(status, errors: errors) }
    }
}
