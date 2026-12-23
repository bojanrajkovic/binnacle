import KubeKit
import SwiftUI
import Testing
@testable import ResourcesUI

@Suite struct ColumnLayoutTests {
    typealias Layout = TableColumnCustomization<ResourceTable.Row>

    let columns = [ResourceTable.Column(name: "Name"), ResourceTable.Column(name: "Node", priority: 1)]

    /// Returns the visibility saved for a column after the user changes it from `old` to `new`.
    private func saved(_ column: String, from old: Visibility = .automatic, to new: Visibility, wide: Bool) -> Visibility {
        var before = Layout()
        before[visibility: column] = old
        var after = before
        after[visibility: column] = new
        return after.forgettingDefaults(since: before, columns: columns, wide: wide)[visibility: column]
    }

    @Test func keepsAChoiceThatDiffersFromTheDefault() {
        #expect(saved("Name", to: .hidden, wide: false) == .hidden)
        #expect(saved("Node", to: .visible, wide: false) == .visible)
        #expect(saved("Node", to: .hidden, wide: true) == .hidden)
    }

    @Test func removesAChoiceThatRestoresTheDefault() {
        #expect(saved("Name", from: .hidden, to: .visible, wide: false) == .automatic)
        #expect(saved("Node", from: .visible, to: .hidden, wide: false) == .automatic)
        #expect(saved("Node", from: .hidden, to: .visible, wide: true) == .automatic)
    }

    /// SwiftUI also saves the layout when the user resizes or moves a column.
    @Test func keepsAnEarlierChoiceWhenVisibilityIsUnchanged() {
        #expect(saved("Node", from: .visible, to: .visible, wide: true) == .visible)
        #expect(saved("Node", from: .hidden, to: .hidden, wide: false) == .hidden)
    }
}
