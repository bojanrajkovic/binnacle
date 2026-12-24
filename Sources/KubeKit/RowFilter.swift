import Foundation

/// The two parts of the `/` filter field: typed text, which follows k9s, and label chips:
///
/// - `checkout` keeps rows where any cell matches the regular expression, ignoring case.
/// - `!checkout` keeps rows where no cell matches.
/// - `-l app=checkout` becomes a label chip when you press Return. The window sends the chips to
///   the server as one label selector, and the typed pattern then filters what comes back.
///
/// The filter ignores a leading slash, because k9s users type `/` to start a filter.
public struct RowFilter: Sendable, Equatable {
    public struct Pattern: Sendable, Equatable {
        public let text: String
        public let inverted: Bool

        public init(text: String, inverted: Bool) {
            self.text = text
            self.inverted = inverted
        }
    }

    /// The selector to send with the list request: the chips joined with commas, which
    /// Kubernetes reads as "all of these". Nil when there are no chips.
    public let labelSelector: String?
    /// The typed pattern, or nil when the field is empty or contains `-l` text that is waiting for
    /// Return. Matching that text as a pattern would hide every row.
    public let pattern: Pattern?

    public init(text: String, labels: [String] = []) {
        labelSelector = labels.isEmpty ? nil : labels.joined(separator: ",")

        let trimmed = Self.trimmed(text)
        if trimmed.isEmpty || trimmed.hasPrefix("-l") {
            pattern = nil
        } else if trimmed.hasPrefix("!") {
            let text = String(trimmed.dropFirst())
            pattern = text.isEmpty ? nil : Pattern(text: text, inverted: true)
        } else {
            pattern = Pattern(text: trimmed, inverted: false)
        }
    }

    /// Returns the selector from `-l <selector>` text, or nil when the text doesn't start with
    /// `-l` or has nothing after it.
    public static func labelSelector(in text: String) -> String? {
        let trimmed = trimmed(text)
        guard trimmed.hasPrefix("-l") else { return nil }
        let selector = trimmed.dropFirst(2).trimmingCharacters(in: .whitespaces)
        return selector.isEmpty ? nil : selector
    }

    private static func trimmed(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        return trimmed.hasPrefix("/") ? String(trimmed.dropFirst()) : trimmed
    }

    /// Returns the rows the pattern keeps. A pattern that isn't a valid regular expression is
    /// matched as plain text, so a half-typed `(` doesn't empty the table. The server applies the
    /// label selector before the rows arrive.
    public func apply(to rows: [ResourceTable.Row]) -> [ResourceTable.Row] {
        guard let pattern else { return rows }
        let regex = try? Regex(pattern.text).ignoresCase()

        func matches(_ text: String) -> Bool {
            if let regex { return text.contains(regex) }
            return text.localizedCaseInsensitiveContains(pattern.text)
        }

        return rows.filter { row in
            let hit = row.cells.contains { matches($0.text) } || (row.namespace.map(matches) ?? false)
            return hit != pattern.inverted
        }
    }
}
