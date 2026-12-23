import Foundation

/// Copies files and folders between the Mac and one container, and lists the container's folders.
///
/// Each method runs one `sh` script in the container. `plans/architecture.md` lists the commands
/// that each script needs. Every path is absolute and reaches the script as an argument, so the
/// shell never runs a path as code.
public struct ContainerFiles: Sendable {
    public typealias Progress = @MainActor @Sendable (TransferProgress) -> Void

    private let exec: @Sendable (_ command: [String]) async throws -> any ExecConnection

    public init(cluster: any ClusterClient, pod: PodInfo, container: String) {
        self.init { try await cluster.exec(pod: pod, container: container, command: $0, terminal: false) }
    }

    /// - Parameter exec: Starts a command in the container without a terminal.
    init(exec: @escaping @Sendable (_ command: [String]) async throws -> any ExecConnection) {
        self.exec = exec
    }

    /// Lists one folder without descending into it. An empty path lists the container's working
    /// directory.
    public func list(_ path: String, timeout: Duration = .seconds(5)) async throws -> FolderListing {
        try FolderListing(output: await output(of: FileScript.list, [path], timeout: timeout))
    }

    /// Finds out what's at a path. A symbolic link counts as whatever it points to, and a broken
    /// link counts as a file.
    public func kind(of path: String, timeout: Duration = .seconds(5)) async throws -> PathKind {
        let answer = String(decoding: try await output(of: FileScript.kind, [path], timeout: timeout), as: UTF8.self)
        guard let kind = PathKind(rawValue: answer.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            throw FileTransferError.unreadableAnswer
        }
        return kind
    }

    /// Copies a file or folder to the Mac. Nothing appears at `destination` until the whole copy has
    /// arrived. An item that's already there moves to the Trash.
    ///
    /// - Returns: A warning when files in the folder changed during the copy, or nil.
    public func download(_ path: String, to destination: URL, progress: @escaping Progress) async throws -> DownloadCaveat? {
        let files = FileManager.default
        // This folder is on the destination's volume, so the last step is a rename.
        let staging = try files.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: destination, create: true)
        defer { try? files.removeItem(at: staging) }
        let received = staging.appending(path: "received")
        guard files.createFile(atPath: received.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
        let file = try FileHandle(forWritingTo: received)
        defer { try? file.close() }

        var header = Data()
        var source: DownloadHeader?
        var meter = ProgressMeter()
        let end = try await run(FileScript.download, [path], onOutput: { chunk in
            var body = chunk
            if source == nil {
                header += chunk
                guard let newline = header.firstIndex(of: UInt8(ascii: "\n")) else { return nil }
                let parsed = try DownloadHeader(line: header[..<newline])
                source = parsed
                meter.total = parsed.size
                body = Data(header[header.index(after: newline)...])
            }
            try file.write(contentsOf: body)
            if let update = meter.add(body.count) { await progress(update) }
            return nil
        })
        try file.close()

        let caveat = try DownloadCaveat.check(end.status, errors: end.errors)
        guard let source else { throw FileTransferError.unreadableAnswer }
        if let size = source.size, meter.done < size { throw FileTransferError.incomplete(received: meter.done, expected: size) }

        var finished = received
        if source == .folder {
            finished = staging.appending(path: "contents")
            try files.createDirectory(at: finished, withIntermediateDirectories: false)
            try await checkNames(in: received, staging: staging)
            // macOS tar refuses entries that would land outside the folder it extracts into.
            try await MacTar.run(["-xf", received.path, "-C", finished.path])
            // Moving a folder needs write permission on it, and the mode from the container may
            // not include that.
            let mode = try files.attributesOfItem(atPath: finished.path)[.posixPermissions] as? Int ?? 0o755
            try files.setAttributes([.posixPermissions: mode | 0o700], ofItemAtPath: finished.path)
        }
        try Task.checkCancellation()
        if files.fileExists(atPath: destination.path) { try files.trashItem(at: destination, resultingItemURL: nil) }
        try files.moveItem(at: finished, to: destination)
        return caveat
    }

    /// Copies a file or folder into the container. The bytes go to a temporary file beside
    /// `destination` first, so a dropped connection never damages what's already there.
    ///
    /// When the source is a file, an existing file keeps its mode and owner. When it's a folder, an
    /// existing folder keeps the files that the source doesn't have, and replaced files get the Mac
    /// files' modes.
    public func upload(_ source: URL, to destination: String, progress: @escaping Progress) async throws {
        let source = source.resolvingSymlinksInPath()
        let files = FileManager.default
        let attributes = try files.attributesOfItem(atPath: source.path)
        let mode = String((attributes[.posixPermissions] as? Int ?? 0o644) & 0o777, radix: 8)
        let temporary = (destination as NSString).deletingLastPathComponent + "/.binnacle-\(UUID().uuidString)"
        guard attributes[.type] as? FileAttributeType == .typeDirectory else {
            return try await send(source, FileScript.uploadFile, [temporary, destination, mode], progress: progress)
        }

        let staging = files.temporaryDirectory.appending(path: "binnacle-\(UUID().uuidString)")
        try files.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: staging) }
        let archive = staging.appending(path: "archive.tar")
        try await MacTar.archive(source, to: archive, listing: staging.appending(path: "names"))
        try await send(archive, FileScript.uploadFolder, [temporary, destination], progress: progress)
    }

    /// Fails when an archive holds names that this Mac's disk treats as the same file, such as `a` and
    /// `A`. tar would keep only the last one and report success.
    private func checkNames(in archive: URL, staging: URL) async throws {
        let volume = try staging.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey])
        let list = staging.appending(path: "names")
        guard FileManager.default.createFile(atPath: list.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
        try await MacTar.run(["-tf", archive.path], output: FileHandle(forWritingTo: list))
        let names = String(decoding: try Data(contentsOf: list), as: UTF8.self).split(separator: "\n").map(String.init)
        if let pair = MacTar.collision(in: names, ignoringCase: volume.volumeSupportsCaseSensitiveNames != true) {
            throw FileTransferError.sameName(pair.0, pair.1)
        }
    }

    // MARK: - Running scripts

    /// Sends a file to an upload script, which takes the file's size as its first argument.
    private func send(_ file: URL, _ script: String, _ arguments: [String], progress: @escaping Progress) async throws {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        let size = Int(try handle.seekToEnd())
        try handle.seek(toOffset: 0)
        var output = ""
        let end = try await run(FileScript.reportingExit(script), [String(size)] + arguments, input: { connection in
            var meter = ProgressMeter(total: size)
            await progress(TransferProgress(done: 0, total: size))
            while meter.done < size {
                try Task.checkCancellation()
                let chunk: Data?
                do { chunk = try handle.read(upToCount: min(64 * 1024, size - meter.done)) } catch {
                    throw FileTransferError.sourceUnreadable(error.localizedDescription)
                }
                guard let chunk, !chunk.isEmpty else { throw FileTransferError.sourceChanged(file.lastPathComponent) }
                try await connection.send(ExecFrame.input(chunk))
                if let update = meter.add(chunk.count) { await progress(update) }
            }
        }, onOutput: { data in
            output += String(decoding: data, as: UTF8.self)
            guard let report = FileScript.exitReport(in: output) else { return nil }
            output = report.messages
            return .exited(code: report.code)
        })
        guard end.status == .exited(code: 0) else {
            throw FileTransferError.failed(end.status, errors: output + end.errors)
        }
    }

    /// Runs a script that must finish within `timeout`, and returns its output.
    private func output(of script: String, _ arguments: [String], timeout: Duration) async throws -> Data {
        var output = Data()
        let end = try await run(script, arguments, timeout: timeout, onOutput: { output += $0; return nil })
        guard end.status == .exited(code: 0) else { throw FileTransferError.failed(end.status, errors: end.errors) }
        return output
    }

    /// Runs a script until it reports its exit status. Cancelling the task closes the connection.
    ///
    /// - Parameters:
    ///   - input: Sends the script's standard input, while `onOutput` receives what it prints.
    ///   - onOutput: Receives standard output in order. Returning a status ends the run early.
    /// - Throws: `FileTransferError.connectionLost` when the connection closes before the status.
    private func run(
        _ script: String, _ arguments: [String], timeout: Duration? = nil,
        input: (@Sendable (any ExecConnection) async throws -> Void)? = nil,
        onOutput: (Data) async throws -> ExecStatus?
    ) async throws -> (status: ExecStatus, errors: String) {
        let connection = try await exec(FileScript.command(script, arguments))
        let deadline = timeout.map { ContinuousClock.now + $0 }
        let timer = deadline.map { deadline in
            Task {
                try await Task.sleep(until: deadline)
                connection.close()
            }
        }
        let sender = input.map { input in
            Task {
                do {
                    try await input(connection)
                } catch {
                    connection.close()
                    throw error
                }
            }
        }
        defer {
            timer?.cancel()
            sender?.cancel()
            connection.close()
        }

        return try await withTaskCancellationHandler {
            var errors = Data()
            while true {
                let frame: ExecFrame?
                do {
                    frame = try await connection.receive()
                } catch {
                    try Task.checkCancellation()
                    if let deadline, ContinuousClock.now >= deadline { throw FileTransferError.timedOut }
                    // The sender closes the connection when it can't read the whole file, so
                    // report that instead of a lost connection.
                    if let sender, case .failure(let problem as FileTransferError) = await sender.result { throw problem }
                    throw FileTransferError.connectionLost(error.localizedDescription)
                }
                switch frame {
                case .output(let data):
                    if let status = try await onOutput(data) { return (status, String(decoding: errors, as: UTF8.self)) }
                case .errorOutput(let data): errors += data
                case .status(let status): return (status, String(decoding: errors, as: UTF8.self))
                case nil: continue
                }
            }
        } onCancel: {
            connection.close()
        }
    }
}

/// The scripts that ``ContainerFiles`` runs. They use only what dash, bash, and BusyBox share.
enum FileScript {
    static func command(_ script: String, _ arguments: [String]) -> [String] {
        ["sh", "-c", script, "sh"] + arguments
    }

    /// Prints the folder's path, then `d` or `f` and the name for each entry. Each item ends in a
    /// zero byte, because a file name can't contain one. Arguments: the folder.
    static let list = """
        cd "${1:-.}" || exit
        [ -r . ] || { echo "$PWD: Permission denied" >&2; exit 1; }
        printf '%s\\0' "$PWD"
        for f in * .[!.]* ..?*; do
          if [ -d "$f" ]; then printf 'd%s\\0' "$f"
          elif [ -e "$f" ] || [ -L "$f" ]; then printf 'f%s\\0' "$f"
          fi
        done
        """

    /// Prints a ``PathKind``. Arguments: the path.
    static let kind = """
        if [ -d "$1" ]; then echo folder
        elif [ -e "$1" ] || [ -L "$1" ]; then echo file
        else echo missing
        fi
        """

    /// Prints a ``DownloadHeader`` line, then a file's bytes or a folder's tar archive. `LC_ALL=C`
    /// keeps tar's messages in English for ``DownloadCaveat``. A file with no disk blocks, such as one
    /// in `/sys`, can report a size that's wrong, so its size is left out. Arguments: the path.
    static let download = """
        export LC_ALL=C
        if [ -d "$1" ]; then
          cd "$1" && echo d && exec tar -cf - .
        else
          size=$(stat -L -c '%b %s' "$1" 2>/dev/null)
          case "$size" in "0 "*) size= ;; esac
          echo "f${size#* }" && exec cat "$1"
        fi
        """

    // An upload script reads exactly the number of bytes in its first argument. The v4 exec
    // protocol can't close standard input, so `cat` would wait forever. When the connection drops,
    // `head` exits 0 with fewer bytes, so the script checks the temporary file's size before it
    // touches the destination.

    /// Makes a script print its messages and then its exit code to standard output.
    ///
    /// A script can fail before it reads all of its input, for example when the disk is full. If
    /// it exited then, the server might not send the exit status, or might close the connection
    /// during the upload, and the reason would be lost. So the script discards input until
    /// Binnacle closes the connection.
    static func reportingExit(_ script: String) -> String {
        // The outer shell keeps stderr open. If a command closes stderr, containerd also closes the
        // command's standard input, which cuts the upload short.
        //
        // The final `:` keeps the shell running. Without it, BusyBox replaces the shell with
        // `cat`, and the original stdout closes. The server can then drop the connection before the
        // exit code arrives.
        "(\n\(script)\n) 2>&1\necho \"binnacle-exit $?\"\ncat > /dev/null\n:"
    }

    /// Finds the exit code at the end of a ``reportingExit(_:)`` script's output, and the messages
    /// before it. Returns nil until the whole line has arrived.
    static func exitReport(in output: String) -> (code: Int, messages: String)? {
        guard let match = output.firstMatch(of: /binnacle-exit (\d+)\n$/), let code = Int(match.1) else { return nil }
        return (code, String(output[..<match.range.lowerBound]))
    }

    /// Writing into an existing file empties it first, so the script checks the free space before
    /// it writes. It skips the check when the image has no `df`. Arguments: the size, the
    /// temporary file, the destination, and the mode for a new file.
    static let uploadFile = """
        if [ -e "$3" ] && [ ! -w "$3" ]; then echo "$3 isn't writable." >&2; exit 1; fi
        if head -c "$1" > "$2" && [ "$(wc -c < "$2")" -eq "$1" ]; then :; else rm -f "$2"; exit 1; fi
        if [ -e "$3" ] || [ -L "$3" ]; then
          free=$(df -Pk "$3" 2>/dev/null | { read -r _; read -r _ _ _ kb _; echo "$kb"; })
          case "$free" in ''|*[!0-9]*) free=$1 ;; esac
          if [ "$free" -lt $(($1 / 1024)) ]; then
            rm -f "$2"; echo "There isn't enough free space to replace $3 safely." >&2; exit 1
          fi
          if cat "$2" > "$3"; then rm -f "$2"; else echo "The complete upload is in $2." >&2; exit 1; fi
        else
          chmod "$4" "$2" && mv "$2" "$3" || { rm -f "$2"; exit 1; }
        fi
        """

    /// `-o` makes the container's user the owner of the files, instead of the Mac user's ID. By
    /// default, GNU tar resets the modes of existing folders and replaces links to folders. Two
    /// options that BusyBox tar doesn't have turn that off. Arguments: the size, the temporary
    /// file, and the destination.
    static let uploadFolder = """
        case "$(tar --version 2>/dev/null)" in
          *GNU*) keep="--keep-directory-symlink --no-overwrite-dir" ;;
          *) keep= ;;
        esac
        head -c "$1" > "$2" && [ "$(wc -c < "$2")" -eq "$1" ] && mkdir -p "$3" && tar -xof "$2" -C "$3" $keep
        status=$?
        rm -f "$2"
        exit $status
        """
}

/// What's at a path in a container.
public enum PathKind: String, Sendable {
    case file, folder, missing
}

/// The contents of one folder in a container.
public struct FolderListing: Sendable, Equatable {
    public struct Entry: Sendable, Hashable, Identifiable {
        public let name: String
        public let isFolder: Bool
        public var id: String { name }

        public init(name: String, isFolder: Bool) {
            self.name = name
            self.isFolder = isFolder
        }
    }

    /// The folder's absolute path.
    public let path: String
    /// The entries, sorted as Finder sorts names.
    public let entries: [Entry]

    /// Reads what ``FileScript/list`` prints.
    init(output: Data) throws {
        let fields = output.split(separator: 0).map { String(decoding: $0, as: UTF8.self) }
        guard let path = fields.first, path.hasPrefix("/") else { throw FileTransferError.unreadableAnswer }
        self.path = path
        entries = fields.dropFirst()
            .map { Entry(name: String($0.dropFirst()), isFolder: $0.hasPrefix("d")) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}

/// A typed path, split into the folder to list and the name typed so far.
public struct TypedPath: Sendable, Equatable {
    /// An absolute path that ends in `/`.
    public let folder: String
    /// The text after the last `/`. Empty when the path ends in `/`.
    public let name: String

    /// - Parameter workingDirectory: The folder that a path without a leading `/` starts from.
    public init(_ text: String, workingDirectory: String) {
        let base = workingDirectory.hasSuffix("/") ? workingDirectory : workingDirectory + "/"
        let absolute = text.hasPrefix("/") ? text : base + text
        let slash = absolute.lastIndex(of: "/") ?? absolute.startIndex
        folder = String(absolute[...slash])
        name = String(absolute[absolute.index(after: slash)...])
    }

    /// The whole path, without a trailing `/` unless it's the root folder.
    public var full: String {
        name.isEmpty && folder != "/" ? String(folder.dropLast()) : folder + name
    }
}

/// How much of a copy is done.
public struct TransferProgress: Sendable, Equatable {
    public let done: Int
    /// Nil when the size isn't known in advance, as for a folder's archive or a file in `/proc`.
    public let total: Int?

    public init(done: Int, total: Int?) {
        self.done = done
        self.total = total
    }
}

/// Counts copied bytes and limits updates to ten a second, so a fast copy doesn't flood the UI.
private struct ProgressMeter {
    var total: Int?
    private(set) var done = 0
    private var lastUpdate: ContinuousClock.Instant?

    init(total: Int? = nil) {
        self.total = total
    }

    /// Counts the bytes. Returns the progress to show, or nil when the last update is too recent.
    mutating func add(_ count: Int) -> TransferProgress? {
        done += count
        let now = ContinuousClock.now
        if done != total, let lastUpdate, now - lastUpdate < .milliseconds(100) { return nil }
        lastUpdate = now
        return TransferProgress(done: done, total: total)
    }
}

/// The first line that ``FileScript/download`` prints: `d` for a folder, or `f` and the file's size.
enum DownloadHeader: Equatable {
    case folder
    /// The size is nil when the image has no `stat`, and for a file that uses no disk space, such as
    /// one in `/proc` or `/sys`.
    case file(size: Int?)

    init(line: Data) throws {
        let text = String(decoding: line, as: UTF8.self)
        switch text.first {
        case "d": self = .folder
        case "f": self = .file(size: Int(text.dropFirst()).flatMap { $0 > 0 ? $0 : nil })
        default: throw FileTransferError.unreadableAnswer
        }
    }

    var size: Int? {
        switch self {
        case .folder: nil
        case .file(let size): size
        }
    }
}

/// A warning that files in a downloaded folder changed, shrank, or were deleted during the copy.
public enum DownloadCaveat: Sendable, Equatable {
    /// The number of files that changed while tar read them. If a process appended to a file, the
    /// copy ends at the file's earlier size. If a process rewrote it, the copy can mix old and new
    /// contents. tar prints the same message for both.
    case changed(Int)
    /// These files shrank or disappeared. tar fills the rest of a shrunken file with zeros.
    case damaged([String])

    public var message: String {
        switch self {
        case .changed(1): "1 file changed during the copy."
        case .changed(let count): "\(count) files changed during the copy."
        case .damaged(let names): "These files shrank or were deleted during the copy, so their copies are incomplete or missing: \(names.joined(separator: ", "))"
        }
    }

    /// Decides whether a download is complete. GNU tar exits 1 when a file changed, shrank, or was
    /// deleted, and still archives the rest. BusyBox tar also exits 1 when it stops partway
    /// through. This method accepts exit code 1 only when every message is one of those three from
    /// GNU tar.
    ///
    /// - Throws: `FileTransferError.failed` for every other status or message.
    static func check(_ status: ExecStatus, errors: String) throws -> DownloadCaveat? {
        if status == .exited(code: 0) { return nil }
        let failure = FileTransferError.failed(status, errors: errors)
        let lines = errors.split(whereSeparator: \.isNewline)
        guard status == .exited(code: 1), !lines.isEmpty else { throw failure }
        var changed: Set<Substring> = []
        var damaged: [String] = []
        for line in lines {
            if let match = line.wholeMatch(of: /tar: (.+): file changed as we read it/) {
                changed.insert(match.1)
            } else if let match = line.wholeMatch(of: /tar: (.+): File (?:shrank by \d+ bytes?; padding with zeros|removed before we read it)/) {
                damaged.append(match.1.hasPrefix("./") ? String(match.1.dropFirst(2)) : String(match.1))
            } else {
                throw failure
            }
        }
        return damaged.isEmpty ? .changed(changed.count) : .damaged(damaged)
    }
}

public enum FileTransferError: Error, LocalizedError, Equatable {
    /// The command in the container failed. The message is what it printed, or its exit status
    /// when it printed nothing.
    case failed(String)
    case connectionLost(String)
    case timedOut
    case incomplete(received: Int, expected: Int)
    /// The file on the Mac got shorter during an upload.
    case sourceChanged(String)
    /// Reading the file on the Mac failed during an upload.
    case sourceUnreadable(String)
    /// The container printed something other than what the script prints.
    case unreadableAnswer
    /// The Mac's disk can't hold both of these names in one folder.
    case sameName(String, String)
    /// tar on the Mac couldn't pack or unpack a folder.
    case archive(String)
    /// Binnacle runs tar to copy a folder, and an iOS app can't start another program.
    case foldersNeedMac

    static func failed(_ status: ExecStatus, errors: String) -> FileTransferError {
        let message = errors.trimmingCharacters(in: .whitespacesAndNewlines)
        if !message.isEmpty { return .failed(message) }
        return switch status {
        case .exited(let code): .failed("The command in the container exited with code \(code).")
        case .failed(let message): .failed(message)
        }
    }

    public var errorDescription: String? {
        switch self {
        case .failed(let message): message
        case .connectionLost(let reason): "The connection to the container closed. \(reason)"
        case .timedOut: "The container didn't answer in time."
        case .incomplete(let received, let expected): "The copy stopped after \(received) of \(expected) bytes."
        case .sourceChanged(let name): "\(name) got shorter during the upload."
        case .sourceUnreadable(let reason): "The file on this Mac can't be read. \(reason)"
        case .unreadableAnswer: "The container sent an answer that Binnacle can't read."
        case .sameName(let first, let second): "This Mac's disk treats \(first) and \(second) as the same name, so it can't hold both."
        case .archive(let message): "tar on this Mac failed: \(message)"
        case .foldersNeedMac: "Binnacle can copy a folder only on a Mac."
        }
    }
}

/// Runs macOS's own tar.
enum MacTar {
    /// Finds two names that would be one file on this Mac. APFS also treats composed and decomposed
    /// accents as the same name, and so does Swift's `==`.
    static func collision(in names: [String], ignoringCase: Bool) -> (String, String)? {
        var seen: [String: String] = [:]
        for name in names {
            if let first = seen.updateValue(name, forKey: ignoringCase ? name.lowercased() : name) { return (first, name) }
        }
        return nil
    }

    /// Packs a folder's contents without an entry for the folder itself, because unpacking that
    /// entry would change the mode of a folder that already exists in the container.
    ///
    /// BusyBox tar ignores long names in the default pax format, so this uses GNU's format. The
    /// other options leave out metadata that only macOS reads.
    static func archive(_ folder: URL, to archive: URL, listing: URL) async throws {
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        try Data(names.map { "./\($0)\0" }.joined().utf8).write(to: listing)
        try await run([
            "-cf", archive.path, "--format", "gnutar", "--no-xattrs", "--no-mac-metadata", "--no-acls", "--no-fflags",
            "-C", folder.path, "--null", "-T", listing.path,
        ])
    }

    static func run(_ arguments: [String], output: FileHandle = .nullDevice) async throws {
        #if os(macOS)
        let running = RunningProcess()
        let process = running.process
        process.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        process.arguments = arguments
        // An app opened from Finder has no locale, and tar then rejects names that aren't ASCII.
        process.environment = ["LC_ALL": "en_US.UTF-8"]
        process.standardOutput = output
        let (exits, stderr) = try running.start()

        let status = await withTaskCancellationHandler {
            // A cancelled task stops iterating a stream at once, so wait in a task of its own.
            await Task { await exits.first { _ in true } }.value
        } onCancel: {
            running.process.terminate()
        }

        try Task.checkCancellation()
        guard status == 0 else {
            throw FileTransferError.archive(String(decoding: await stderr.value, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
        }
        #else
        throw FileTransferError.foldersNeedMac
        #endif
    }
}
