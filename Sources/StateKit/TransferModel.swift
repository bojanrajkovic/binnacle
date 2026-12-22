import Foundation
import KubeKit
import Observation

/// The state of one Transfer Files sheet: the path being typed, the folder listed below it, and the
/// copy.
///
/// The model stores each listing under its folder. When the typed folder changes, the model
/// cancels the listing in progress, so a late result can't replace the one on screen.
@Observable @MainActor
public final class TransferModel {
    public enum Direction: Hashable, Sendable {
        case download, upload
    }

    /// An upload whose destination has been checked.
    public struct Upload: Equatable, Sendable {
        public let source: URL
        public let destination: String
        public let isFolder: Bool
    }

    public enum Phase: Equatable, Sendable {
        case choosing
        /// Looking at what's already at an upload's destination.
        case checking
        /// Something is already at the upload's destination.
        case confirmingReplace(Upload)
        /// The progress is nil until the first bytes move.
        case copying(TransferProgress?)
        /// `file` is the finished download on the Mac, and nil for an upload.
        case finished(message: String, caveat: DownloadCaveat?, file: URL?)
        case failed(String)
    }

    public enum Listing: Equatable, Sendable {
        case loaded([FolderListing.Entry])
        case failed(String)
    }

    public let target: ObjectRef
    /// The context's name, for the replace confirmation.
    public let context: String
    public private(set) var phase: Phase = .choosing
    public var direction: Direction = .download
    /// The file or folder on the Mac to upload.
    public var source: URL?
    public private(set) var containers: [String] = []
    /// The container to copy to or from. Changing it starts again from that container's working
    /// directory.
    public var container: String? {
        didSet {
            guard container != oldValue else { return }
            let shown = path
            Task { await openWorkingDirectory(replacing: shown) }
        }
    }
    /// The typed path in the container.
    public var path = "" {
        didSet {
            guard path != oldValue else { return }
            highlighted = nil
            if typed.folder != TypedPath(oldValue, workingDirectory: workingDirectory).folder { listFolder() }
        }
    }
    /// The index in `matches` of the entry that Tab completes. It's nil until the user presses an
    /// arrow key, and again after the path changes. While it's nil, Tab completes the first match
    /// of the typed name.
    public private(set) var highlighted: Int?
    /// Why the sheet can't reach the pod's containers.
    public private(set) var problem: String?

    private let cluster: any ClusterClient
    private let refusal: @MainActor () -> String?
    private var pod: PodInfo?
    private var workingDirectory = "/"
    private var listings: [String: Listing] = [:]
    private var listTask: Task<Void, Never>?
    private var copyTask: Task<Void, Never>?

    /// - Parameter refusal: Returns why the context refuses uploads, or nil when it allows them. The
    ///   model asks again before each upload, because the setting can change while the sheet is open.
    public init(target: ObjectRef, cluster: any ClusterClient, refusal: @escaping @MainActor () -> String?) {
        self.target = target
        self.cluster = cluster
        self.refusal = refusal
        context = cluster.context.name
    }

    // MARK: - Browsing

    /// Finds the pod's containers and lists the first one's working directory.
    public func load() async {
        do {
            pod = try await cluster.pods(for: target).first
            containers = pod?.containers ?? []
            container = containers.first
        } catch {
            problem = error.localizedDescription
        }
    }

    public var uploadRefusal: String? { refusal() }

    /// The folder that `path` is in, and the name typed so far.
    public var typed: TypedPath { TypedPath(path, workingDirectory: workingDirectory) }

    /// The listing of the folder in `path`, or nil while it loads.
    public var listing: Listing? { listings[typed.folder] }

    /// The listed entries whose names start with the name typed so far.
    public var matches: [FolderListing.Entry] {
        guard case .loaded(let entries) = listing else { return [] }
        let name = typed.name
        return name.isEmpty ? entries : entries.filter { $0.name.range(of: name, options: [.anchored, .caseInsensitive]) != nil }
    }

    public func moveHighlight(by delta: Int) {
        let count = matches.count
        guard count > 0 else { return }
        highlighted = min(max((highlighted ?? (delta > 0 ? -1 : count)) + delta, 0), count - 1)
    }

    /// Completes the highlighted entry, or the first match of a typed name.
    ///
    /// - Returns: False when there's nothing to complete, so Tab can move to the next control.
    public func completeHighlighted() -> Bool {
        guard let entry = matches[safe: highlighted ?? 0], highlighted != nil || !typed.name.isEmpty,
              entry.isFolder || entry.name != typed.name else { return false }
        complete(entry)
        return true
    }

    /// Puts an entry's name in the path. A folder also gets a `/`, which lists it.
    public func complete(_ entry: FolderListing.Entry) {
        path = typed.folder + entry.name + (entry.isFolder ? "/" : "")
    }

    /// Forgets the listings and lists the current folder again.
    public func reloadListing() {
        listings = [:]
        listFolder()
    }

    private var files: ContainerFiles? {
        guard let pod, let container else { return nil }
        return ContainerFiles(cluster: cluster, pod: pod, container: container)
    }

    /// Lists the working directory and puts it in `path`, unless the user has changed `path` from
    /// `shown`.
    private func openWorkingDirectory(replacing shown: String) async {
        listTask?.cancel()
        listings = [:]
        guard let files, let chosen = container else { return }
        let opened: Result<FolderListing, Error>
        do { opened = .success(try await files.list("")) } catch { opened = .failure(error) }
        // Discard the listing if the user picked another container in the meantime.
        guard chosen == container else { return }

        switch opened {
        case .success(let listing):
            workingDirectory = listing.path
            let folder = listing.path.hasSuffix("/") ? listing.path : listing.path + "/"
            listings[folder] = .loaded(listing.entries)
            if path == shown { path = folder }
        case .failure(let error):
            workingDirectory = "/"
            listings["/"] = .failed(error.localizedDescription)
            if path == shown { path = "/" }
        }
        listFolder()
    }

    /// Lists the folder in `path`, unless it's already listed. It waits 150 ms first, so when the
    /// user types `/usr/lib/` quickly, it lists only the last folder.
    private func listFolder() {
        listTask?.cancel()
        let folder = typed.folder
        guard listings[folder] == nil, let files, let chosen = container else { return }
        listTask = Task {
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
            let result: Listing
            do { result = .loaded(try await files.list(folder).entries) } catch { result = .failed(error.localizedDescription) }
            guard !Task.isCancelled, chosen == container else { return }
            listings[folder] = result
        }
    }

    // MARK: - Copying

    public var isCopying: Bool {
        switch phase {
        case .checking, .copying: true
        case .choosing, .confirmingReplace, .finished, .failed: false
        }
    }

    /// Whether the sheet has everything it needs to start.
    public var canStart: Bool {
        guard files != nil, !isCopying else { return false }
        return switch direction {
        case .download: typed.full != "/"
        case .upload: source != nil && uploadRefusal == nil
        }
    }

    /// The name to suggest in the save panel.
    public var downloadName: String { (typed.full as NSString).lastPathComponent }

    public func download(to destination: URL) {
        guard let files else { return }
        let path = typed.full
        copy { model in
            let caveat = try await files.download(path, to: destination) { model.show($0) }
            return .finished(message: "Downloaded \(destination.lastPathComponent).", caveat: caveat, file: destination)
        }
    }

    /// Uploads `source`, or asks first when something is already at the destination. If `path` is
    /// an existing folder, the upload goes into that folder.
    public func upload() {
        guard let files, let source else { return }
        if let refusal = uploadRefusal { return phase = .failed(refusal) }
        let path = typed.full
        run(.checking) { model in
            let isFolder = try source.resolvingSymlinksInPath().resourceValues(forKeys: [.isDirectoryKey]).isDirectory ?? false
            // `lastPathComponent` splits an accented letter in two, which Linux treats as another name.
            let name = try source.resourceValues(forKeys: [.nameKey]).name ?? source.lastPathComponent
            var destination = path
            var existing = try await files.kind(of: destination)
            if existing == .folder {
                destination = (path == "/" ? "" : path) + "/" + name
                existing = try await files.kind(of: destination)
            }
            let upload = Upload(source: source, destination: destination, isFolder: isFolder)
            switch existing {
            case .missing:
                try Task.checkCancellation()
                model.send(upload)
                return nil
            case .file where !isFolder, .folder where isFolder:
                return .confirmingReplace(upload)
            case .file:
                return .failed("\(destination) is a file, so a folder can't replace it.")
            case .folder:
                return .failed("\(destination) is a folder, so a file can't replace it.")
            }
        }
    }

    /// Runs the upload that the user confirmed.
    public func replace(_ upload: Upload) {
        // The context could have been marked read-only while the dialog was open.
        if let refusal = uploadRefusal { return phase = .failed(refusal) }
        send(upload)
    }

    /// Stops the copy, or closes the replace confirmation. If an upload's last byte hasn't
    /// arrived, the container's script deletes its temporary file. Otherwise the upload finishes.
    public func cancel() {
        copyTask?.cancel()
        copyTask = nil
        phase = .choosing
    }

    /// Stops the listing and the copy when the sheet closes.
    public func close() {
        listTask?.cancel()
        cancel()
    }

    private func send(_ upload: Upload) {
        guard let files else { return }
        copy { model in
            try await files.upload(upload.source, to: upload.destination) { model.show($0) }
            // The new file may be in a folder that's already listed.
            model.reloadListing()
            return .finished(message: "Uploaded \(upload.destination).", caveat: nil, file: nil)
        }
    }

    private func copy(_ work: @escaping @MainActor (TransferModel) async throws -> Phase) {
        run(.copying(nil), work)
    }

    /// Shows `phase` while `work` runs, then the phase that `work` returns. Nil means `work` already
    /// started the next step.
    private func run(_ phase: Phase, _ work: @escaping @MainActor (TransferModel) async throws -> Phase?) {
        copyTask?.cancel()
        self.phase = phase
        copyTask = Task {
            let next: Phase?
            do { next = try await work(self) } catch { next = .failed(error.localizedDescription) }
            // `cancel` already set the phase, or a newer copy owns it.
            guard !Task.isCancelled, let next else { return }
            self.phase = next
        }
    }

    private func show(_ progress: TransferProgress) {
        if case .copying = phase { phase = .copying(progress) }
    }
}
