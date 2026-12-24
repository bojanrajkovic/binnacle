import KubeKit
import Testing
@testable import ResourcesUI

@Suite struct CardLayoutTests {
    private func table(_ columns: [String], _ rows: [[String]]) -> ResourceTable {
        ResourceTable(
            columns: columns.map { ResourceTable.Column(name: $0) },
            rows: rows.enumerated().map { index, cells in
                ResourceTable.Row(id: "\(index)", name: cells[0], namespace: nil, created: nil, owners: [], cells: cells.map { .text($0) })
            })
    }

    @Test func fieldsFollowTheServerOrderAndExcludeHeaderColumns() {
        let pods = table(
            ["Name", "Ready", "Status", "Restarts", "Age", "IP", "Node"],
            [["api", "1/1", "Running", "0", "6d", "10.0.0.7", "worker-1"]])
        let layout = CardLayout(pods, limit: 3)
        #expect(layout.status == 2)
        #expect(layout.age == 4)
        #expect(layout.fields.map(\.name) == ["Ready", "Restarts", "IP"])
    }

    @Test func eachFieldReservesItsLongestValue() {
        let nodes = table(["Name", "Roles"], [["a", "worker"], ["b", "control-plane"], ["c", ""]])
        #expect(CardLayout(nodes, limit: 4).fields.map(\.longest) == ["control-plane"])
    }

    @Test func columnsWithNoValuesAreLeftOut() {
        let services = table(
            ["Name", "Selector", "External-IP", "Ports", "Zone"],
            [["a", "", "<none>", "80/TCP", "<none>"], ["b", "", "<none>", "443/TCP", "b1"]])
        let fields = CardLayout(services, limit: 4).fields
        #expect(fields.map(\.name) == ["Ports", "Zone"])
        // One row does show `<none>`, so the field needs room for it.
        #expect(fields.last?.longest == "<none>")
    }

    /// An Events table has no Name column, and its first column is Last Seen.
    @Test func fieldsIncludeTheFirstColumnWhenThereIsNoNameColumn() {
        let events = table(["Last Seen", "Type", "Reason"], [["2m", "Warning", "BackOff"]])
        #expect(CardLayout(events, limit: 4).fields.map(\.name) == ["Last Seen", "Type", "Reason"])
    }

    @Test func statusUsesPhaseWhenThereIsNoStatusColumn() {
        #expect(CardLayout(table(["Name", "Phase"], [["a", "Active"]]), limit: 4).status == 1)
    }
}
