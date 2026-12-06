import Foundation

/// One line of container output.
public struct LogLine: Sendable, Equatable, Identifiable {
    public let id: Int
    public let pod: String
    public let container: String
    /// The kubelet's timestamp for the line, as the API server prints it (RFC 3339 with nanoseconds).
    public let timestamp: String
    public let text: String
    public let level: LogLevel

    public init(id: Int, pod: String, container: String, timestamp: String, text: String) {
        self.id = id
        self.pod = pod
        self.container = container
        self.timestamp = timestamp
        self.text = text
        level = LogLevel(line: text)
    }

    /// Splits a line requested with `timestamps=true` into its timestamp and text.
    /// A line with no leading timestamp, which a container runtime can produce for partial writes,
    /// is returned whole.
    public static func split(_ raw: String) -> (timestamp: String, text: String) {
        guard let space = raw.firstIndex(of: " "), raw[..<space].contains("T"), raw[..<space].first?.isNumber == true else { return ("", raw) }
        return (String(raw[..<space]), String(raw[raw.index(after: space)...]))
    }

    /// The time of day from the timestamp, such as `14:02:27`.
    public var clock: String {
        guard let start = timestamp.firstIndex(of: "T") else { return "" }
        return String(timestamp[timestamp.index(after: start)...].prefix(8))
    }
}

/// A severity guessed from keywords, for coloring. Binnacle doesn't parse structured logs.
public enum LogLevel: Sendable, Equatable {
    case error
    case warning
    case normal

    public init(line: String) {
        // Only the start of the line is searched: levels sit near the front, and a stack trace or
        // JSON payload further along can mention "error" on a healthy line.
        let head = line.prefix(120).lowercased()
        if ["error", "fatal", "panic", "level=err", "\"level\":\"error\""].contains(where: head.contains) {
            self = .error
        } else if ["warn"].contains(where: head.contains) {
            self = .warning
        } else {
            self = .normal
        }
    }
}

/// What to ask the API server for when reading logs.
public struct LogOptions: Sendable, Equatable {
    public var container: String?
    /// Read the container's previous run, the one before its last restart.
    public var previous: Bool
    public var follow: Bool
    public var tailLines: Int

    public init(container: String? = nil, previous: Bool = false, follow: Bool = true, tailLines: Int = 500) {
        self.container = container
        self.previous = previous
        self.follow = follow
        self.tailLines = tailLines
    }

    var query: [URLQueryItem] {
        var items = [
            URLQueryItem(name: "timestamps", value: "true"),
            URLQueryItem(name: "tailLines", value: String(tailLines)),
        ]
        if let container { items.append(URLQueryItem(name: "container", value: container)) }
        if previous { items.append(URLQueryItem(name: "previous", value: "true")) }
        // A previous run has ended, so there is nothing to follow.
        if follow, !previous { items.append(URLQueryItem(name: "follow", value: "true")) }
        return items
    }
}

/// Keeps the most recent lines of a log, so following a busy pod for hours uses bounded memory.
public struct LogBuffer: Sendable, Equatable {
    public private(set) var lines: [LogLine] = []
    /// How many lines have been dropped from the front.
    public private(set) var dropped = 0
    public let capacity: Int
    private var nextID = 0

    public init(capacity: Int = 50_000) {
        self.capacity = capacity
    }

    public mutating func append(raw: String, pod: String, container: String) {
        let (timestamp, text) = LogLine.split(raw)
        lines.append(LogLine(id: nextID, pod: pod, container: container, timestamp: timestamp, text: text))
        nextID += 1
        // Dropping in chunks keeps appends cheap: removing one line from the front each time
        // would shift the whole array per line.
        if lines.count > capacity + capacity / 10 {
            let excess = lines.count - capacity
            lines.removeFirst(excess)
            dropped += excess
        }
    }

    public mutating func removeAll() {
        lines.removeAll()
        dropped = 0
    }

    /// The lines whose text matches a pattern, ignoring case. An empty pattern keeps every line,
    /// and an invalid regular expression is matched as plain text.
    public func filtered(by pattern: String) -> [LogLine] {
        guard !pattern.isEmpty else { return lines }
        if let regex = try? Regex(pattern).ignoresCase() {
            return lines.filter { $0.text.contains(regex) }
        }
        return lines.filter { $0.text.localizedCaseInsensitiveContains(pattern) }
    }
}
