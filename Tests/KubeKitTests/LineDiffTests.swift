import Testing
@testable import KubeKit

@Suite struct LineDiffTests {
    /// Formats a diff as `diff -u` does, with `@@` between hunks.
    private func printed(_ old: String, _ new: String) -> String {
        LineDiff(from: old, to: new).hunks.map { hunk in
            hunk.map { line in
                switch line.change {
                case .unchanged: " \(line.text)"
                case .removed: "-\(line.text)"
                case .added: "+\(line.text)"
                }
            }.joined(separator: "\n")
        }.joined(separator: "\n@@\n")
    }

    @Test func identicalTextsProduceAnEmptyDiff() {
        #expect(LineDiff(from: "a\nb\n", to: "a\nb\n").hunks.isEmpty)
    }

    @Test func aChangeShowsThreeLinesAroundIt() {
        #expect(printed("1\n2\n3\n4\n5\n6\n7\n8\n9", "1\n2\n3\n4\nfive\n6\n7\n8\n9") == " 2\n 3\n 4\n-5\n+five\n 6\n 7\n 8")
    }

    @Test func distantChangesAreSeparateHunksAndNearOnesShareOne() {
        let old = (1...20).map(String.init)
        func changing(_ lines: Int...) -> String { old.map { lines.contains(Int($0)!) ? "x" : $0 }.joined(separator: "\n") }
        let text = old.joined(separator: "\n")
        #expect(LineDiff(from: text, to: changing(3, 18)).hunks.count == 2)
        // Each change shows three lines of context, so the two changes cover all six lines between
        // them and share a hunk.
        #expect(LineDiff(from: text, to: changing(5, 12)).hunks.count == 1)
        #expect(LineDiff(from: text, to: changing(5, 13)).hunks.count == 2)
    }

    @Test func composedAndDecomposedCharactersDiffer() {
        #expect(LineDiff(from: "caf\u{E9}", to: "cafe\u{301}").hunks.count == 1)
    }

    @Test func linesAddedAndRemovedAtTheEnds() {
        #expect(printed("a\nb", "new\na") == "+new\n a\n-b")
        #expect(printed("", "a") == "-\n+a")
    }
}
