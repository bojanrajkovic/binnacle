import Foundation

/// A message in the API server's WebSocket exec protocol, `v5.channel.k8s.io`.
///
/// Every binary message starts with a channel byte:
///
/// - 0: stdin
/// - 1: stdout
/// - 2: stderr
/// - 3: the status that the server sends when the command ends
/// - 4: terminal resizes
///
/// With a terminal, the server merges stderr into stdout.
public enum ExecFrame: Sendable, Equatable {
    case output(Data)
    /// What the command wrote to stderr. Only a command without a terminal sends it.
    case errorOutput(Data)
    case status(ExecStatus)

    /// The client offers v4 too, because API servers before 1.30 support only v4. Both versions use
    /// the same exec channels. v5 adds only a close signal, which the client doesn't send.
    public static let subprotocols = ["v5.channel.k8s.io", "v4.channel.k8s.io"]

    /// Returns a command that runs bash if the container has it, and sh otherwise. The command
    /// exports `BINNACLE_SHELL=<marker>`, so ``foregroundProbe(marker:)`` can find the shell.
    public static func shell(marker: String) -> [String] {
        ["sh", "-c", "export BINNACLE_SHELL=\(marker); command -v bash >/dev/null && exec bash || exec sh"]
    }

    /// Returns a command that prints `idle` when the marked shell is waiting at its prompt, and
    /// `busy` when a command runs in the foreground.
    ///
    /// The probe finds the shell in `/proc` by its marker. The shell's children inherit the marker
    /// too, but only the shell leads its session, so the probe skips any process whose ID differs
    /// from its session ID. In `/proc/<pid>/stat`, after the command name in parentheses, the
    /// fields are state, parent, process group, session, terminal, and the terminal's foreground
    /// process group. The shell is idle when its own process group is in the foreground.
    public static func foregroundProbe(marker: String) -> [String] {
        let script = """
            for d in /proc/[0-9]*; do
              grep -q "BINNACLE_SHELL=\(marker)" "$d/environ" 2>/dev/null || continue
              s=$(cat "$d/stat") || continue
              set -- ${s##*) }
              [ "${d#/proc/}" = "$4" ] || continue
              if [ "$3" = "$6" ]; then echo idle; else echo busy; fi
            done
            """
        return ["sh", "-c", script]
    }

    /// Decodes one message. Returns nil for an empty message or for any channel other than 1, 2, or 3.
    public init?(message: Data) {
        guard let channel = message.first else { return nil }
        let payload = Data(message.dropFirst())
        switch channel {
        case 1: self = .output(payload)
        case 2: self = .errorOutput(payload)
        case 3: self = .status(ExecStatus(json: payload))
        default: return nil
        }
    }

    /// Prefixes keystrokes with the stdin channel byte.
    public static func input(_ data: Data) -> Data {
        Data([0]) + data
    }

    /// Encodes a resize message with the terminal's new size.
    public static func resize(columns: Int, rows: Int) -> Data {
        Data([4]) + Data(#"{"Width":\#(columns),"Height":\#(rows)}"#.utf8)
    }

    /// Builds the query for a command. The API server reads the command from one `command` item per
    /// argument.
    ///
    /// A terminal turns each `\n` that the command prints into `\r\n`, which corrupts a file, so a
    /// command that copies files runs without one.
    public static func query(container: String, command: [String], terminal: Bool) -> [URLQueryItem] {
        [
            URLQueryItem(name: "container", value: container),
            URLQueryItem(name: "stdin", value: "true"),
            URLQueryItem(name: "stdout", value: "true"),
            URLQueryItem(name: "stderr", value: String(!terminal)),
            URLQueryItem(name: "tty", value: String(terminal)),
        ] + command.map { URLQueryItem(name: "command", value: $0) }
    }
}

/// Whether a shell is waiting at its prompt, as ``ExecFrame/foregroundProbe(marker:)`` reports it.
public enum ShellActivity: Sendable, Equatable {
    /// The shell waits at its prompt.
    case idle
    /// A command runs in the foreground.
    case busy
    /// The probe failed, for example because the image lacks `grep` or hides `/proc`.
    case unknown

    init(output: String) {
        self = switch output.trimmingCharacters(in: .whitespacesAndNewlines) {
        case "idle": .idle
        case "busy": .busy
        default: .unknown
        }
    }

    /// Reads the probe's output until the probe reports its exit status, then closes the probe. If
    /// the probe doesn't finish within `timeout`, the result is `unknown`.
    public init(reading probe: any ExecConnection, timeout: Duration = .seconds(5)) async {
        let deadline = Task {
            try await Task.sleep(for: timeout)
            probe.close()
        }
        defer {
            deadline.cancel()
            probe.close()
        }
        var output = Data()
        do {
            while true {
                switch try await probe.receive() {
                case .output(let data): output += data
                case .status: self.init(output: String(decoding: output, as: UTF8.self)); return
                case .errorOutput, nil: continue
                }
            }
        } catch {
            self = .unknown
        }
    }
}

/// How an exec command ended.
public enum ExecStatus: Sendable, Equatable {
    case exited(code: Int)
    /// The server reported a failure without an exit code, for example because the container
    /// doesn't exist.
    case failed(String)

    /// Reads the `Status` object that the server sends on channel 3. For a non-zero exit, the
    /// server sends a `Failure` status, and the cause whose reason is `ExitCode` contains the code
    /// in its `message`.
    init(json: Data) {
        struct Status: Decodable {
            struct Details: Decodable { let causes: [Cause]? }
            struct Cause: Decodable { let reason: String?; let message: String? }
            let status: String?
            let message: String?
            let details: Details?
        }
        guard let status = try? JSONDecoder().decode(Status.self, from: json) else {
            self = .failed(String(decoding: json, as: UTF8.self))
            return
        }
        if status.status == "Success" {
            self = .exited(code: 0)
        } else if let code = status.details?.causes?.first(where: { $0.reason == "ExitCode" })?.message.flatMap(Int.init) {
            self = .exited(code: code)
        } else {
            self = .failed(status.message ?? "The command failed.")
        }
    }
}

/// A connection to a command that runs in a container.
public protocol ExecConnection: Sendable {
    /// Sends a message built by ``ExecFrame/input(_:)`` or ``ExecFrame/resize(columns:rows:)``.
    func send(_ message: Data) async throws
    /// Waits for the next message from the command. Returns nil for a message that the caller
    /// should skip, and throws when the connection closes.
    func receive() async throws -> ExecFrame?
    func close()
}

/// A WebSocket to the API server's `exec` subresource.
final class WebSocketExecConnection: ExecConnection {
    private let task: URLSessionWebSocketTask

    init(task: URLSessionWebSocketTask) {
        self.task = task
        task.resume()
    }

    func send(_ message: Data) async throws {
        try await task.send(.data(message))
    }

    func receive() async throws -> ExecFrame? {
        guard case .data(let message) = try await task.receive() else { return nil }
        return ExecFrame(message: message)
    }

    func close() {
        task.cancel(with: .normalClosure, reason: nil)
    }
}
