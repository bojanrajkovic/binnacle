import Foundation
import SwiftkubeClient

/// A kubeconfig user's `exec` entry: a command that prints a credential, such as `kubelogin`,
/// `aws eks get-token`, or `gcloud`.
///
/// Binnacle runs exec plugins itself instead of letting swiftkube run them. `resolve` looks the
/// command up on the login shell's PATH (``LoginPath``), `run` passes the kubeconfig's `env`
/// entries to the plugin, and ``Credentials`` runs the plugin again before its credential expires.
public struct ExecPlugin: Sendable, Equatable {
    public let command: String
    public let arguments: [String]
    /// The kubeconfig's `env` entries.
    public let environment: [String: String]
    public let apiVersion: String
    public let installHint: String?

    public init(command: String, arguments: [String], environment: [String: String], apiVersion: String, installHint: String?) {
        self.command = command
        self.arguments = arguments
        self.environment = environment
        self.apiVersion = apiVersion
        self.installHint = installHint
    }

    init(_ config: ExecConfig) {
        self.init(
            command: config.command, arguments: config.args ?? [],
            environment: Dictionary((config.env ?? []).map { ($0.name, $0.value) }, uniquingKeysWith: { _, last in last }),
            apiVersion: config.apiVersion, installHint: config.installHint)
    }

    /// Returns the path of the executable that `command` names, or nil if none matches. A command
    /// that contains a slash is a path and is used as is. For any other command, `resolve` checks
    /// each PATH directory in order, as a shell does.
    static func resolve(_ command: String, path: String, isExecutable: (String) -> Bool = FileManager.default.isExecutableFile) -> String? {
        if command.contains("/") { return isExecutable(command) ? command : nil }
        return path.split(separator: ":").lazy.map { "\($0)/\(command)" }.first(where: isExecutable)
    }

    /// Builds the plugin's environment from `base`. It sets PATH to `path`, adds the kubeconfig's
    /// `env` entries, and sets `KUBERNETES_EXEC_INFO`. That variable tells the plugin which output
    /// version to print and that it can't prompt the user.
    func environment(base: [String: String], path: String) -> [String: String] {
        var result = base
        result["PATH"] = path
        result.merge(environment) { _, kubeconfig in kubeconfig }
        let info: [String: Any] = ["apiVersion": apiVersion, "kind": "ExecCredential", "spec": ["interactive": false]]
        result["KUBERNETES_EXEC_INFO"] = String(decoding: (try? JSONSerialization.data(withJSONObject: info)) ?? Data(), as: UTF8.self)
        return result
    }

    #if os(macOS)
    /// Runs the plugin and decodes what it prints. Standard input is empty, because Binnacle has no
    /// terminal to prompt in.
    func run(path: String, base: [String: String], timeout: Duration = .seconds(60)) async throws -> Credential {
        guard let executable = Self.resolve(command, path: path) else { throw ExecPluginError.notFound(command, installHint: installHint) }
        let running = RunningProcess()
        let process = running.process
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.environment = environment(base: base, path: path)
        let output = Pipe()
        process.standardOutput = output
        let (exits, stderr) = try running.start()
        let stdout = Task.detached { await output.fileHandleForReading.readAll() }
        let status: Int32? = await withTaskGroup(of: Int32?.self) { group in
            group.addTask { await exits.first { _ in true } }
            group.addTask {
                try? await Task.sleep(for: timeout)
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
        guard let status else {
            running.process.terminate()
            throw ExecPluginError.timedOut(command)
        }
        guard status == 0 else {
            let message = String(decoding: await stderr.value, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            throw ExecPluginError.failed(command, status: status, message: message)
        }
        return try Credential(json: await stdout.value)
    }
    #else
    func run(path: String, base: [String: String]) async throws -> Credential {
        throw ExecPluginError.unsupported(command)
    }
    #endif
}

#if os(macOS)
/// Wraps a `Process` so a timeout task can call `terminate()` on it. `Process` isn't `Sendable`,
/// but `terminate()` is safe to call from any thread.
final class RunningProcess: @unchecked Sendable {
    let process = Process()

    /// Starts the process with no input. The returned stream yields the exit status, and the task
    /// returns what the process printed to stderr. The task reads while the process runs, so a
    /// process that prints more than a pipe's buffer can keep writing.
    func start() throws -> (exits: AsyncStream<Int32>, errors: Task<Data, Never>) {
        let errors = Pipe()
        process.standardInput = FileHandle.nullDevice
        process.standardError = errors
        let (exits, exited) = AsyncStream.makeStream(of: Int32.self)
        process.terminationHandler = { exited.yield($0.terminationStatus); exited.finish() }
        try process.run()
        return (exits, Task.detached { await errors.fileHandleForReading.readAll() })
    }
}
#endif

/// Caches the credential from an exec plugin or an OIDC provider. `current(now:)` fetches one when
/// no credential is cached or the cached one expires within 30 seconds. Callers that ask during a
/// fetch wait for its result.
public actor Credentials {
    private let fetch: @Sendable (_ rejected: Credential.Secret?) async throws -> Credential
    private var rejected: Credential.Secret?
    private var cached: Credential?
    private var running: Task<Credential, Error>?

    /// Calls `fetch` with the last credential that the API server rejected, so `fetch` can avoid
    /// returning that credential again.
    init(fetch: @escaping @Sendable (_ rejected: Credential.Secret?) async throws -> Credential) {
        self.fetch = fetch
    }

    public init(plugin: ExecPlugin, path: @escaping @Sendable () async -> String = { await LoginPath.current }) {
        self.init { _ in try await plugin.run(path: await path(), base: ProcessInfo.processInfo.environment) }
    }

    public func current(now: Date = .now) async throws -> Credential {
        if let cached, !cached.needsRefresh(now: now) { return cached }
        if let running { return try await running.value }
        let task = Task { [fetch, rejected] in try await fetch(rejected) }
        running = task
        defer { running = nil }
        let credential = try await task.value
        cached = credential
        return credential
    }

    /// Clears the cached credential if it matches `secret`, so the next call to `current(now:)`
    /// fetches a new one. If another request already replaced the cached credential, `reject` keeps the new one.
    public func reject(_ secret: Credential.Secret) {
        guard cached?.secret == secret else { return }
        cached = nil
        rejected = secret
    }
}

extension FileHandle {
    /// Starts a thread that reads to the end of the file, and returns the data.
    ///
    /// `readDataToEndOfFile` blocks its thread until every process that writes to the pipe closes
    /// it. Swift runs all tasks on about one thread per CPU core. If tasks made that call, a few
    /// hung processes could block all of those threads, and timeouts couldn't run.
    func readAll() async -> Data {
        await withCheckedContinuation { continuation in
            Thread.detachNewThread { continuation.resume(returning: self.readDataToEndOfFile()) }
        }
    }
}
