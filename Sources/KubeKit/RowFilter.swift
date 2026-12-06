import Foundation

/// What the `/` filter field means, following k9s:
///
/// - `checkout` keeps rows where any cell matches the regular expression, ignoring case.
/// - `!checkout` keeps rows where no cell matches.
/// - `-l app=checkout` asks the server for objects with that label selector.
public enum RowFilter: Sendable, Equatable {
    case none
    case matching(pattern: String, inverted: Bool)
    case labels(String)

    public init(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty {
            self = .none
        } else if trimmed.hasPrefix("-l") {
            let selector = trimmed.dropFirst(2).trimmingCharacters(in: .whitespaces)
            self = selector.isEmpty ? .none : .labels(selector)
        } else if trimmed.hasPrefix("!") {
            let pattern = String(trimmed.dropFirst())
            self = pattern.isEmpty ? .none : .matching(pattern: pattern, inverted: true)
        } else {
            self = .matching(pattern: trimmed, inverted: false)
        }
    }

    /// The label selector to send with the list request, when the filter is one.
    public var labelSelector: String? {
        if case .labels(let selector) = self { selector } else { nil }
    }

    /// Returns the rows the filter keeps. A pattern that isn't a valid regular expression is
    /// matched as plain text, so a half-typed `(` doesn't empty the table.
    public func apply(to rows: [ResourceTable.Row]) -> [ResourceTable.Row] {
        guard case .matching(let pattern, let inverted) = self else { return rows }
        let regex = try? Regex(pattern).ignoresCase()

        func matches(_ text: String) -> Bool {
            if let regex { return text.contains(regex) }
            return text.localizedCaseInsensitiveContains(pattern)
        }

        return rows.filter { row in
            let hit = row.cells.contains { matches($0.text) } || (row.namespace.map(matches) ?? false)
            return hit != inverted
        }
    }
}
