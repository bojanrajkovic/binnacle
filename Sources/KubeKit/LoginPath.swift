import Foundation
import Synchronization

/// Reads the PATH that the user's login shell sets, which includes the directories of credential
/// plugins such as `kubelogin` and `aws`. An app opened from Finder inherits launchd's PATH,
/// `/usr/bin:/bin:/usr/sbin:/sbin`, which leaves out Homebrew, mise, and asdf.
public enum LoginPath {
    /// The login shell's PATH, read once per launch. If the shell fails or takes longer than five
    /// seconds, this is `fallback`: launchd's PATH with Homebrew's two directories in front.
    public static var current: String {
        get async { await lookup.value }
    }

    static let fallback = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
    private static let marker = "__BINNACLE_PATH__"
    #if os(macOS)
    private static let lookup = Task { await read() ?? fallback }

    /// Runs the user's shell with `-i -l`, as Terminal does, so the shell reads both the login files
    /// and `.zshrc`. Tools such as mise add their directories to PATH in `.zshrc`.
    private static func read() async -> String? {
        let shell = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
        let running = RunningProcess()
        let process = running.process
        process.executableURL = URL(fileURLWithPath: shell)
        process.arguments = ["-i", "-l", "-c", "printf '%s%s%s' '\(marker)' \"$PATH\" '\(marker)'"]
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let output = Pipe()
        process.standardOutput = output
        do { try process.run() } catch { return nil }
        // The timeout resumes the continuation even if a background process that a startup file
        // started keeps the pipe open.
        let data: Data? = await withCheckedContinuation { continuation in
            let result = Mutex<CheckedContinuation<Data?, Never>?>(continuation)
            let finish: @Sendable (Data?) -> Void = { data in result.withLock { $0.take() }?.resume(returning: data) }
            Task.detached { finish(await output.fileHandleForReading.readAll()) }
            Task.detached {
                try? await Task.sleep(for: .seconds(5))
                running.process.terminate()
                finish(nil)
            }
        }
        return data.flatMap { extract(from: String(decoding: $0, as: UTF8.self)) }
    }
    #else
    /// Always returns `fallback`, because an iOS app can't run a login shell.
    private static let lookup = Task { fallback }
    #endif

    /// Returns the text between the first two markers, or nil if it's missing or empty. Startup
    /// files can print banners or terminal escape codes before the command runs, so `read` wraps
    /// the PATH in markers.
    static func extract(from output: String) -> String? {
        let parts = output.components(separatedBy: marker)
        guard parts.count >= 3, !parts[1].isEmpty else { return nil }
        return parts[1]
    }
}
