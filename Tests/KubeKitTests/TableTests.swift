import Foundation
import Testing
@testable import KubeKit

func fixture(_ name: String, extension suffix: String = "json") throws -> Data {
    let url = try #require(Bundle.module.url(forResource: name, withExtension: suffix, subdirectory: "Fixtures"))
    return try Data(contentsOf: url)
}

@Suite struct ResourceTableTests {
    let table: ResourceTable

    init() throws {
        table = try ResourceTable(json: try fixture("pods-table"))
    }

    @Test func numbersRepeatedColumnNames() throws {
        let json = Data("""
            {"columnDefinitions":[{"name":"Name"},{"name":"Status"},{"name":"status","priority":1},{"name":"Status","priority":1}],
             "rows":[{"cells":["checkout-tls","True","Issued","Valid until June"]}]}
            """.utf8)
        let table = try ResourceTable(json: json)
        #expect(table.columns.map(\.name) == ["Name", "Status", "status (2)", "Status (3)"])
        #expect(table.index(ofColumn: "Status (3)") == 3)
    }

    @Test func decodesColumnsWithPriority() {
        #expect(table.columns.map(\.name) == ["Name", "Ready", "Status", "Restarts", "Age", "IP", "Node"])
        #expect(table.columns.filter { $0.priority == 0 }.count == 5)
    }

    @Test func decodesRowIdentityFromObjectMetadata() throws {
        let row = try #require(table.rows.first)
        #expect(row.name == "checkout-api-7d9f8b6c4-m8wzn")
        #expect(row.namespace == "payments")
        #expect(row.id == "0c1f6c1e-52a1-4f0e-9a43-6f1f0f4f0a01")
        #expect(row.created != nil)
        #expect(row.owners == [
            OwnerReference(apiVersion: "apps/v1", kind: "ReplicaSet", name: "checkout-api-7d9f8b6c4", uid: "5b0e2d7a-81c4-4e39-b2f6-1d7a9c3e8f20", controller: true),
        ])
        #expect(table.rows[1].owners.isEmpty)
    }

    @Test func ownerTypeMatchesGroupAndKindAtAnyVersion() {
        let replicaSets = ResourceType(group: "apps", version: "v1", resource: "replicasets", kind: "ReplicaSet", namespaced: true)
        let nodes = ResourceType(group: "", version: "v1", resource: "nodes", kind: "Node", namespaced: false)
        let types = [replicaSets, nodes]
        func owner(_ apiVersion: String, _ kind: String) -> OwnerReference {
            OwnerReference(apiVersion: apiVersion, kind: kind, name: "x", uid: "x", controller: true)
        }
        #expect(owner("apps/v1beta2", "ReplicaSet").type(in: types) == replicaSets)
        #expect(owner("v1", "Node").type(in: types) == nodes)
        #expect(owner("extensions/v1beta1", "ReplicaSet").type(in: types) == nil)
        #expect(owner("example.com/v1", "Widget").type(in: types) == nil)
    }

    @Test func decodesNumbersAndNullCells() {
        #expect(table.rows[1].cells[3] == .number(17))
        #expect(table.rows[1].cells[3].text == "17")
        #expect(table.rows[3].cells[5] == .empty)
    }

    @Test(arguments: ["0", "-3", "0.5", "123456789012345678", "9223372036854775807", "1e+300"])
    func showsNumbersAsWrittenInTheJSON(number: String) throws {
        let cell = try JSONDecoder().decode(ResourceTable.Cell.self, from: Data(number.utf8))
        #expect(cell.text == number)
        #expect(cell.value == Double(number))
    }

    @Test func decodesNullRowsAsEmptyTable() throws {
        let json = Data(#"{"columnDefinitions":[{"name":"Name","type":"string"}],"rows":null}"#.utf8)
        #expect(try ResourceTable(json: json).rows.isEmpty)
    }

    @Test func rejectsAnObjectThatIsNotATable() {
        #expect(throws: DecodingError.self) {
            try ResourceTable(json: Data(#"{"kind":"PodList","items":[]}"#.utf8))
        }
    }

    @Test func sortsNamesTheWayFinderDoes() {
        let names = table.sortedRows(by: TableSort(column: "Name")).map(\.name)
        #expect(names.suffix(2) == ["webhook-relay-2", "webhook-relay-10"])
    }

    @Test func sortsNumbersNumerically() {
        let restarts = table.sortedRows(by: TableSort(column: "Restarts", ascending: false)).map { $0.cells[3].text }
        #expect(restarts == ["17", "2", "0", "0"])
    }

    @Test func sortsAgeByCreationTimeNotText() {
        // As text, "12d" < "3m" < "41m" < "6d". By time, 3m is youngest and 12d oldest.
        let ages = table.sortedRows(by: TableSort(column: "Age")).map { $0.cells[4].text }
        #expect(ages == ["3m", "41m", "6d", "12d"])
    }

    @Test func sortsQuantitiesBySize() {
        // A PVC's Capacity cell is text. As text, "1Ti" < "200Gi" < "500Mi" < "8Gi".
        let capacities = ["8Gi", "1Ti", "500Mi", "200Gi"]
        let pvcs = ResourceTable(
            columns: [ResourceTable.Column(name: "Name"), ResourceTable.Column(name: "Capacity")],
            rows: capacities.map { ResourceTable.Row(id: $0, name: "data-\($0)", namespace: nil, created: nil, owners: [], cells: [.text("data-\($0)"), .text($0)]) })
        let sorted = pvcs.sortedRows(by: TableSort(column: "Capacity")).map { $0.cells[1].text }
        #expect(sorted == ["500Mi", "8Gi", "200Gi", "1Ti"])
    }

    @Test func unknownSortColumnKeepsServerOrder() {
        #expect(table.sortedRows(by: TableSort(column: "Nope")) == table.rows)
    }
}

@Suite struct RowFilterTests {
    let table: ResourceTable

    init() throws {
        table = try ResourceTable(json: try fixture("pods-table"))
    }

    @Test func ignoresALeadingSlash() {
        #expect(RowFilter(text: "/ledger") == RowFilter(text: "ledger"))
        #expect(RowFilter(text: "/!ledger") == RowFilter(text: "!ledger"))
        #expect(RowFilter(text: "/").pattern == nil)
        #expect(RowFilter.labelSelector(in: "/-l app=ledger") == "app=ledger")
    }

    @Test func parsesTheTypedText() {
        #expect(RowFilter(text: "").pattern == nil)
        #expect(RowFilter(text: "  relay ").pattern == .init(text: "relay", inverted: false))
        #expect(RowFilter(text: "!relay").pattern == .init(text: "relay", inverted: true))
        #expect(RowFilter(text: "!").pattern == nil)
    }

    @Test func typedLabelTextIsIgnoredUntilReturn() {
        let filter = RowFilter(text: "-l app=checkout")
        #expect(filter.pattern == nil)
        #expect(filter.labelSelector == nil)
    }

    @Test func readsALabelSelectorFromTypedText() {
        #expect(RowFilter.labelSelector(in: " -l app=checkout ") == "app=checkout")
        #expect(RowFilter.labelSelector(in: "-l env in (prod,staging)") == "env in (prod,staging)")
        #expect(RowFilter.labelSelector(in: "-l") == nil)
        #expect(RowFilter.labelSelector(in: "relay") == nil)
    }

    @Test func joinsLabelChipsWithCommas() {
        #expect(RowFilter(text: "", labels: ["app=checkout", "tier!=db"]).labelSelector == "app=checkout,tier!=db")
        #expect(RowFilter(text: "", labels: []).labelSelector == nil)
    }

    @Test func combinesLabelsWithAPattern() {
        let filter = RowFilter(text: "relay-2$", labels: ["app=x"])
        #expect(filter.labelSelector == "app=x")
        #expect(filter.apply(to: table.rows).count == 1)
    }

    @Test func matchesAnyCellIgnoringCase() {
        #expect(RowFilter(text: "crashloop").apply(to: table.rows).map(\.name) == ["checkout-api-7d9f8b6c4-q4tjr"])
        #expect(RowFilter(text: "ip-10-0-3").apply(to: table.rows).map(\.name) == ["webhook-relay-10"])
    }

    @Test func matchesRegularExpressions() {
        #expect(RowFilter(text: "m8wzn|relay-2$").apply(to: table.rows).count == 2)
    }

    @Test func invertedFilterKeepsTheRest() {
        #expect(RowFilter(text: "!Running").apply(to: table.rows).count == 2)
    }

    @Test func invalidRegexFallsBackToPlainText() {
        #expect(RowFilter(text: "relay-(").apply(to: table.rows).isEmpty)
        #expect(RowFilter(text: "(").apply(to: table.rows).isEmpty)
        #expect(RowFilter(text: "[api").apply(to: table.rows).isEmpty)
    }

    @Test func labelsAloneLeaveRowsToTheServer() {
        #expect(RowFilter(text: "", labels: ["app=x"]).apply(to: table.rows).count == 4)
    }
}

@Suite struct HealthTests {
    let table: ResourceTable

    init() throws {
        table = try ResourceTable(json: try fixture("pods-table"))
    }

    @Test func readsPodRows() {
        #expect(table.rows.map { Health(row: $0, in: table) } == [.healthy, .failing, .healthy, .pending])
    }

    @Test(arguments: [
        ("Running", Health.healthy), ("Completed", .finished), ("ImagePullBackOff", .failing), ("ErrImagePull", .failing),
        ("Terminating", .pending), ("Init:0/2", .pending), ("ContainerCreating", .pending), ("Evicted", .failing),
        ("Ready,SchedulingDisabled", .pending), ("NotReady", .failing),
    ])
    func classifiesStatusWords(word: String, expected: Health) {
        #expect(Health(status: word) == expected)
    }

    @Test func partlyReadyWorkloadIsPending() {
        let table = ResourceTable(
            columns: [.init(name: "Name"), .init(name: "Ready")],
            rows: [.init(id: "1", name: "checkout-api", namespace: "payments", created: nil, owners: [], cells: [.text("checkout-api"), .text("2/3")])])
        #expect(Health(row: table.rows[0], in: table) == .pending)
    }

    @Test func readyFalseIsFailing() {
        let table = ResourceTable(
            columns: [.init(name: "Name"), .init(name: "Ready")],
            rows: [.init(id: "1", name: "tls", namespace: nil, created: nil, owners: [], cells: [.text("tls"), .text("False")])])
        #expect(Health(row: table.rows[0], in: table) == .failing)
    }

    @Test func rowWithoutStatusCellsIsUnknown() {
        let table = ResourceTable(
            columns: [.init(name: "Name"), .init(name: "Data")],
            rows: [.init(id: "1", name: "config", namespace: nil, created: nil, owners: [], cells: [.text("config"), .number(3)])])
        #expect(Health(row: table.rows[0], in: table) == .unknown)
    }

    @Test func aFailingRowNeedsAttention() {
        #expect(table.needsAttention)
        var healthy = table
        healthy.rows = [table.rows[0], table.rows[2]]
        #expect(!healthy.needsAttention)
    }

    @Test func aWarningEventNeedsAttention() {
        func events(_ type: String) -> ResourceTable {
            ResourceTable(
                columns: [.init(name: "Last Seen"), .init(name: "Type"), .init(name: "Reason")],
                rows: [.init(id: "1", name: "e1", namespace: "payments", created: nil, owners: [], cells: [.text("2m"), .text(type), .text("BackOff")])])
        }
        #expect(events("Warning").needsAttention)
        #expect(!events("Normal").needsAttention)
    }
}
