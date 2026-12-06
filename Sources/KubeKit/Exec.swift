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
    case status(ExecStatus)

    public static let subprotocol = "v5.channel.k8s.io"

    /// A command that runs bash if the container has it, and sh otherwise.
    public static let shell = ["sh", "-c", "command -v bash >/dev/null && exec bash || exec sh"]

    /// Decodes one message. Returns nil for an empty message or for any channel other than 1, 2, or 3.
    public init?(message: Data) {
        guard let channel = message.first else { return nil }
        let payload = Data(message.dropFirst())
        switch channel {
        case 1, 2: self = .output(payload)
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

    /// Builds the query for an interactive command in a terminal. The API server reads the command
    /// from one `command` item per argument.
    public static func query(container: String, command: [String]) -> [URLQueryItem] {
        [
            URLQueryItem(name: "container", value: container),
            URLQueryItem(name: "stdin", value: "true"),
            URLQueryItem(name: "stdout", value: "true"),
            URLQueryItem(name: "stderr", value: "false"),
            URLQueryItem(name: "tty", value: "true"),
        ] + command.map { URLQueryItem(name: "command", value: $0) }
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
