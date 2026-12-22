import Foundation
import Synchronization
import Testing
@testable import KubeKit

/// Copies files to and from a container. The container runs BusyBox, or Debian for the GNU tar tests.
@Suite(.enabled(if: KindCluster.isAvailable))
struct FileTransferTests {
    /// Bytes that a terminal would change, in many messages.
    static let binary = Data((0..<5_000_000).map { UInt8(truncatingIfNeeded: $0 &* 31) }) + Data("\r\n\n\0\u{4}".utf8)

    /// Creates a namespace and a folder on the Mac, and deletes both when `body` ends.
    static func with(
        image: String, _ body: (ContainerFiles, URL, @Sendable (String) async throws -> String) async throws -> Void
    ) async throws {
        let scratch = FileManager.default.temporaryDirectory.appending(path: "binnacle-kt-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        try await TestNamespace.with(image: image) { namespace, cluster in
            let pod = try #require(try await namespace.readyPods(cluster).first)
            try await body(ContainerFiles(cluster: cluster, pod: pod, container: "web"), scratch) { script in
                try await shell(script, pod: pod, cluster: cluster)
            }
        }
    }

    /// Runs a script in the container and returns what it prints.
    static func shell(_ script: String, pod: PodInfo, cluster: LiveCluster) async throws -> String {
        let connection = try await cluster.exec(pod: pod, container: "web", command: ["sh", "-c", script], terminal: false)
        defer { connection.close() }
        var output = Data()
        while true {
            switch try await connection.receive() {
            case .output(let data), .errorOutput(let data): output += data
            case .status: return String(decoding: output, as: UTF8.self)
            case nil: continue
            }
        }
    }

    @Test(arguments: [TestNamespace.busybox, TestNamespace.debian])
    func copiesFilesAndFoldersBothWays(image: String) async throws {
        try await Self.with(image: image) { files, scratch, shell in
            let source = scratch.appending(path: "source")
            let long = String(repeating: "n", count: 150)
            try FileManager.default.createDirectory(at: source.appending(path: "é"), withIntermediateDirectories: true)
            try Self.binary.write(to: source.appending(path: "é/\(long)"))
            try Data().write(to: source.appending(path: "empty"))

            _ = try await shell("mkdir -p /tmp/remote /tmp/linked; ln -s /tmp/linked /tmp/remote/link; echo kept > /tmp/remote/kept; chmod 1777 /tmp/remote")
            try FileManager.default.createDirectory(at: source.appending(path: "link"), withIntermediateDirectories: true)
            try Data().write(to: source.appending(path: "link/through"))
            try await files.upload(source, to: "/tmp/remote") { _ in }
            let entries = try await files.list("/tmp/remote").entries
            #expect(entries.map(\.name) == ["é", "empty", "kept", "link"])
            // The upload follows a link to a folder instead of replacing it.
            #expect(try await files.kind(of: "/tmp/linked/through") == .file)
            #expect(try await shell("stat -c '%a %U' /tmp/remote /tmp/remote/empty") == "1777 root\n644 root\n")

            let back = scratch.appending(path: "back")
            #expect(try await files.download("/tmp/remote", to: back) { _ in } == nil)
            #expect(try Data(contentsOf: back.appending(path: "é/\(long)")) == Self.binary)

            try await files.upload(source.appending(path: "empty"), to: "/tmp/empty") { _ in }
            #expect(try await files.kind(of: "/tmp/empty") == .file)
            let file = scratch.appending(path: "file")
            // macOS writes é as two characters, so this takes the name from the listing, as the sheet does.
            _ = try await files.download("/tmp/remote/\(entries[0].name)/\(long)", to: file) { _ in }
            #expect(try Data(contentsOf: file) == Self.binary)
            _ = try await files.download("/proc/self/status", to: scratch.appending(path: "status")) { _ in }
            #expect(try String(contentsOf: scratch.appending(path: "status"), encoding: .utf8).contains("Pid:"))
            // This file reports 4096 bytes and holds fewer.
            _ = try await files.download("/sys/class/net/lo/mtu", to: scratch.appending(path: "mtu")) { _ in }
            #expect(try String(contentsOf: scratch.appending(path: "mtu"), encoding: .utf8) == "65536\n")

            // `/dev/shm` holds 64 MB, which is enough for the temporary file but not for a second copy.
            let large = scratch.appending(path: "large")
            try Data(count: 40 << 20).write(to: large)
            _ = try await shell("echo old > /dev/shm/file")
            await #expect(throws: FileTransferError.failed("There isn't enough free space to replace /dev/shm/file safely.")) {
                try await files.upload(large, to: "/dev/shm/file") { _ in }
            }
            #expect(try await shell("cat /dev/shm/file; ls -A /dev/shm") == "old\nfile\n")

            _ = try await shell("mkdir /tmp/case; touch /tmp/case/a /tmp/case/A")
            await #expect(throws: FileTransferError.self) {
                try await files.download("/tmp/case", to: scratch.appending(path: "case")) { _ in }
            }
        }
    }

    @Test(arguments: [TestNamespace.busybox, TestNamespace.debian])
    func aCancelledUploadLeavesTheOldFileAndNoTemporaryFile(image: String) async throws {
        try await Self.with(image: image) { files, scratch, shell in
            _ = try await shell("mkdir /tmp/remote; echo old > /tmp/remote/file")
            let source = scratch.appending(path: "source")
            // Large enough that the upload is still running when the first progress arrives.
            FileManager.default.createFile(atPath: source.path, contents: nil)
            let handle = try FileHandle(forWritingTo: source)
            try handle.truncate(atOffset: 4 << 30)
            try handle.close()

            let started = AsyncStream.makeStream(of: Void.self)
            let upload = Task {
                try await files.upload(source, to: "/tmp/remote/file") { if $0.done > 0 { started.continuation.yield() } }
            }
            for await _ in started.stream { break }
            #expect(try await files.list("/tmp/remote").entries.count == 2)
            upload.cancel()
            await #expect(throws: CancellationError.self) { try await upload.value }

            try await eventually("the script to delete its temporary file") {
                try await files.list("/tmp/remote").entries.map(\.name) == ["file"]
            }
            #expect(try await shell("cat /tmp/remote/file") == "old\n")
        }
    }

    @Test(arguments: [TestNamespace.busybox, TestNamespace.debian])
    func aReadOnlyFolderRefusesAnUpload(image: String) async throws {
        try await Self.with(image: image) { files, scratch, _ in
            let source = scratch.appending(path: "source")
            try Self.binary.write(to: source)
            // If the script exited as soon as it failed, the server would sometimes close the
            // connection before the container's message arrived. That happens only in some runs, so
            // this tries 48 uploads. `/sys` is mounted read-only in every unprivileged container.
            for _ in 0..<6 {
                await withTaskGroup { group in
                    for _ in 0..<8 {
                        group.addTask {
                            let error = await #expect(throws: FileTransferError.self) { try await files.upload(source, to: "/sys/file") { _ in } }
                            guard case .failed(let message) = error, message.contains("/sys/") else {
                                Issue.record("expected the container's message, not \(String(describing: error))")
                                return
                            }
                        }
                    }
                }
            }
        }
    }

    /// GNU tar reports files that change, shrink, or disappear, and still archives the rest.
    @Test func gnuTarFinishesAFolderWhoseFilesChange() async throws {
        try await Self.with(image: TestNamespace.debian) { files, scratch, shell in
            /// Downloads `/tmp/logs`, and runs `change` as soon as tar opens the large file.
            func download(during change: String, to name: String) async throws -> DownloadCaveat? {
                _ = try await shell("""
                    rm -rf /tmp/logs; mkdir /tmp/logs; head -c 300000000 /dev/zero > /tmp/logs/big
                    for i in 1 2 3 4 5 6 7 8 9; do echo last > /tmp/logs/$i; done
                    (while ! ls -l /proc/[0-9]*/fd 2>/dev/null | grep -q '/tmp/logs/big$'; do :; done; \(change)) >/dev/null 2>&1 &
                    """)
                return try await files.download("/tmp/logs", to: scratch.appending(path: name)) { _ in }
            }
            #expect(try await download(during: "echo more >> /tmp/logs/big", to: "grown") == .changed(1))
            #expect(try await download(during: ": > /tmp/logs/big", to: "shrunk") == .damaged(["big"]))
            for name in ["grown", "shrunk"] {
                #expect(try FileManager.default.contentsOfDirectory(atPath: scratch.appending(path: name).path).count == 10)
            }

            // tar reads the folder's names first, so it reports each deleted file that it hadn't
            // reached yet.
            guard case .damaged(let names) = try await download(during: "rm /tmp/logs/[1-9]", to: "removed") else {
                Issue.record("tar should name the deleted files")
                return
            }
            let copied = try FileManager.default.contentsOfDirectory(atPath: scratch.appending(path: "removed").path)
            #expect(Set(copied).isDisjoint(with: names) && copied.contains("big"))
        }
    }
}
