import Foundation
import KubeKit
import Testing
@testable import StateKit

@MainActor
@Suite struct TransferModelTests {
    private final class ReadOnly { var refusal: String? }
    private let readOnly = ReadOnly()
    private let model: TransferModel
    private let source: URL

    init() async throws {
        let pods = try #require(DemoCluster.types.first { $0.isPod })
        let readOnly = readOnly
        model = TransferModel(
            target: ObjectRef(type: pods, namespace: "payments", name: DemoCluster.failingPod), cluster: DemoCluster()
        ) { readOnly.refusal }
        source = FileManager.default.temporaryDirectory.appending(path: "binnacle-\(UUID().uuidString)/server.yaml")
        try FileManager.default.createDirectory(at: source.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("port: 9090\n".utf8).write(to: source)
        await model.load()
        try await until { model.listing != nil }
    }

    @Test func startsInTheWorkingDirectory() {
        #expect(model.path == "/app/")
        #expect(model.matches.map(\.name).contains("config"))
    }

    @Test func typingFiltersAndTabCompletes() async throws {
        #expect(!model.completeHighlighted())
        model.path = "/app/CO"
        #expect(model.matches.map(\.name) == ["config", "core.dump"])
        #expect(model.completeHighlighted())
        #expect(model.path == "/app/config/")
        try await until { model.listing != nil }
        model.moveHighlight(by: 1)
        #expect(model.completeHighlighted())
        #expect(model.path == "/app/config/features.json")
        // The name is complete, so Tab moves on.
        #expect(!model.completeHighlighted())
    }

    @Test func theWorkingDirectoryDoesNotReplaceATypedPath() async throws {
        model.container = model.containers.last
        model.path = "/etc/ho"
        try await until { model.matches.map(\.name) == ["hostname", "hosts"] }
        #expect(model.path == "/etc/ho")
    }

    @Test func aLateListingDoesNotReplaceTheCurrentOne() async throws {
        model.path = "/etc/"
        try await Task.sleep(for: .milliseconds(160))
        model.path = "/app/config/"
        try await until { model.listing != nil }
        #expect(model.matches.map(\.name).contains("server.yaml"))
        #expect(!model.matches.map(\.name).contains("hosts"))
    }

    @Test func aFolderThatCannotBeListedSaysWhy() async throws {
        model.path = "/nope/"
        try await until { model.listing != nil }
        guard case .failed(let reason) = model.listing else {
            Issue.record("the listing should fail")
            return
        }
        #expect(reason.contains("No such file"))
    }

    @Test func downloadsAFile() async throws {
        model.path = "/app/config/server.yaml"
        let destination = source.deletingLastPathComponent().appending(path: "copy")
        model.download(to: destination)
        try await until { !model.isCopying }
        #expect(model.phase == .finished(message: "Downloaded copy.", caveat: nil, file: destination))
        #expect(FileManager.default.fileExists(atPath: destination.path))
    }

    @Test func anUploadIntoAFolderKeepsTheFilesName() async throws {
        model.source = source
        model.path = "/etc/"
        model.upload()
        try await until { !model.isCopying }
        #expect(model.phase == .finished(message: "Uploaded /etc/server.yaml.", caveat: nil, file: nil))
    }

    @Test func anUploadKeepsAComposedAccent() async throws {
        let accented = source.deletingLastPathComponent().path + "/caf\u{e9}"
        fclose(fopen(accented, "w"))
        model.source = URL(fileURLWithPath: accented)
        model.path = "/etc/"
        model.upload()
        try await until { !model.isCopying }
        guard case .finished(let message, _, _) = model.phase else {
            Issue.record("the upload should finish")
            return
        }
        #expect(Array(message.utf8) == Array("Uploaded /etc/caf\u{e9}.".utf8))
    }

    @Test func anUploadAsksBeforeReplacing() async throws {
        model.source = source
        model.path = "/app/config/"
        model.upload()
        try await until { !model.isCopying }
        let upload = TransferModel.Upload(source: source, destination: "/app/config/server.yaml", isFolder: false)
        #expect(model.phase == .confirmingReplace(upload))
        model.replace(upload)
        try await until { !model.isCopying }
        #expect(model.phase == .finished(message: "Uploaded /app/config/server.yaml.", caveat: nil, file: nil))
    }

    @Test func aFolderCannotReplaceAFile() async throws {
        model.source = source.deletingLastPathComponent()
        model.path = "/etc/hosts"
        model.upload()
        try await until { !model.isCopying }
        #expect(model.phase == .failed("/etc/hosts is a file, so a folder can't replace it."))
    }

    @Test func readOnlyRefusesUploadsButNotDownloads() async throws {
        model.source = source
        model.path = "/app/config/"
        model.upload()
        try await until { !model.isCopying }
        guard case .confirmingReplace(let upload) = model.phase else {
            Issue.record("the upload should ask")
            return
        }

        // The setting changes while the confirmation is open.
        readOnly.refusal = "prod-us-east is read-only."
        model.replace(upload)
        #expect(model.phase == .failed("prod-us-east is read-only."))
        model.upload()
        #expect(model.phase == .failed("prod-us-east is read-only."))
        model.direction = .upload
        #expect(!model.canStart)
        model.direction = .download
        model.path = "/app/server"
        #expect(model.canStart)
    }

    @Test func cancellingADownloadLeavesNoFile() async throws {
        model.path = "/app/core.dump"
        let destination = source.deletingLastPathComponent().appending(path: "core.dump")
        model.download(to: destination)
        try await until { if case .copying(let progress?) = model.phase { progress.done > 0 } else { false } }
        model.cancel()
        #expect(model.phase == .choosing)
        try await Task.sleep(for: .milliseconds(100))
        #expect(model.phase == .choosing)
        #expect(!FileManager.default.fileExists(atPath: destination.path))
    }
}
