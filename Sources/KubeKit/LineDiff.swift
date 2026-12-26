/// The lines that differ between two texts, grouped with a few unchanged lines around each change.
public struct LineDiff: Equatable, Sendable {
    public struct Line: Equatable, Sendable {
        public enum Change: Equatable, Sendable {
            case unchanged, removed, added
        }

        public let change: Change
        public let text: String

        public init(_ change: Change, _ text: String) {
            self.change = change
            self.text = text
        }
    }

    /// Runs of nearby changes, in order. Empty when the texts are the same.
    public let hunks: [[Line]]

    /// How many unchanged lines each hunk shows before and after its changes.
    private static let context = 3

    public init(from old: String, to new: String) {
        let old = old.split(separator: "\n", omittingEmptySubsequences: false)
        let new = new.split(separator: "\n", omittingEmptySubsequences: false)
        // Swift strings are equal when they differ only in Unicode form, such as a composed and a
        // decomposed é. The server stores different bytes for them, so this compares UTF-8.
        var removed = Set<Int>(), added = Set<Int>()
        for change in new.difference(from: old, by: { $0.utf8.elementsEqual($1.utf8) }) {
            switch change {
            case .remove(let offset, _, _): removed.insert(offset)
            case .insert(let offset, _, _): added.insert(offset)
            }
        }

        var lines: [Line] = []
        var oldIndex = 0, newIndex = 0
        while oldIndex < old.count || newIndex < new.count {
            if removed.contains(oldIndex) {
                lines.append(Line(.removed, String(old[oldIndex])))
                oldIndex += 1
            } else if added.contains(newIndex) {
                lines.append(Line(.added, String(new[newIndex])))
                newIndex += 1
            } else {
                lines.append(Line(.unchanged, String(old[oldIndex])))
                oldIndex += 1
                newIndex += 1
            }
        }

        var ranges: [Range<Int>] = []
        for index in lines.indices where lines[index].change != .unchanged {
            let range = max(0, index - Self.context)..<min(lines.count, index + Self.context + 1)
            if let last = ranges.last, range.lowerBound <= last.upperBound {
                ranges[ranges.count - 1] = last.lowerBound..<range.upperBound
            } else {
                ranges.append(range)
            }
        }
        hunks = ranges.map { Array(lines[$0]) }
    }
}
