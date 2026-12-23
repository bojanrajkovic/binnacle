import Foundation
import Testing
@testable import KubeKit

@Suite struct QuantityTests {
    @Test(arguments: [
        ("250m", 0.25), ("1", 1), ("1.5", 1.5), ("123456789n", 0.123456789), ("5u", 0.000005),
        ("1500k", 1_500_000), ("2M", 2_000_000), ("3G", 3e9), ("1e3", 1000),
        ("512Mi", 536_870_912), ("1Gi", 1_073_741_824), ("64Ki", 65536),
    ])
    func parsesQuantities(text: String, value: Double) throws {
        let parsed = try #require(Quantity.parse(text))
        #expect(abs(parsed - value) <= value * 1e-12)
    }

    @Test(arguments: ["", "Mi", "abc", "12Zi", "1.2.3m"])
    func rejectsTextThatIsNotAQuantity(text: String) {
        #expect(Quantity.parse(text) == nil)
    }
}

@Suite struct MetricsTests {
    @Test func podMetricsSumTheirContainers() throws {
        let usage = try Metrics.usage(json: try fixture("pod-metrics"))
        let api = try #require(usage["payments/checkout-api-7d9f8b6c4-m8wzn"])
        #expect(abs((api.cpu ?? 0) - 0.25) < 1e-9)
        #expect(api.memory == Double(318_420 * 1024))
        #expect(usage["payments/ledger-0"]?.memory == Double(2 * 1_073_741_824))
    }

    @Test func nodeMetricsUseTheNodeTotal() throws {
        let usage = try Metrics.usage(json: try fixture("node-metrics"))
        #expect(usage["/ip-10-0-1-42"]?.memory == Double(6_291_456 * 1024))
    }

    @Test func aPodWithNoContainerUsageHasNoneRatherThanZero() throws {
        let json = Data("""
            {"items":[{"metadata":{"name":"ledger-1","namespace":"payments"},"containers":[]}]}
            """.utf8)
        #expect(try Metrics.usage(json: json)["payments/ledger-1"] == ComputeAmounts())
    }

    @Test func podRowsSumTheirContainersRequestsAndLimits() throws {
        let table = try ResourceTable(json: try fixture("pods-table-objects"))
        guard case .pod(let requests, let limits) = table.rows[0].allotment else {
            Issue.record("expected a pod allotment")
            return
        }
        #expect(abs((requests.cpu ?? 0) - 0.35) < 1e-9)
        #expect(requests.memory == Double(448 * 1_048_576))
        #expect(abs((limits.cpu ?? 0) - 1.2) < 1e-9)
        #expect(limits.memory == Double(1152 * 1_048_576))
    }

    @Test func aPodHasALimitOnlyWhenEveryContainerSetsOne() throws {
        let table = try ResourceTable(json: try fixture("pods-table-objects"))
        #expect(table.rows[1].allotment == .pod(requests: ComputeAmounts(cpu: 1, memory: 2_147_483_648), limits: ComputeAmounts()))
        #expect(table.rows[2].allotment == .pod(requests: ComputeAmounts(), limits: ComputeAmounts()))
    }

    @Test func sidecarsCountTowardThePodButOtherInitContainersDoNot() throws {
        let json = Data("""
            {"columnDefinitions":[{"name":"Name"},{"name":"Age"}],
             "rows":[{"cells":["checkout-api-0","2d"],
                      "object":{"kind":"Pod","metadata":{"name":"checkout-api-0","namespace":"payments","uid":"p1"},
                                "spec":{"initContainers":[
                                          {"name":"migrate","resources":{"requests":{"cpu":"2"},"limits":{"cpu":"2"}}},
                                          {"name":"proxy","restartPolicy":"Always","resources":{"requests":{"cpu":"400m"},"limits":{"cpu":"500m"}}}],
                                        "containers":[{"name":"api","resources":{"requests":{"cpu":"100m"},"limits":{"cpu":"1"}}}]}}}]}
            """.utf8)
        let table = try ResourceTable(json: json)
        guard case .pod(let requests, let limits) = table.rows[0].allotment else {
            Issue.record("expected a pod allotment")
            return
        }
        #expect(abs((requests.cpu ?? 0) - 0.5) < 1e-9)
        #expect(abs((limits.cpu ?? 0) - 1.5) < 1e-9)
    }

    @Test func metadataOnlyRowsHaveANilAllotment() throws {
        let table = try ResourceTable(json: try fixture("pods-table"))
        #expect(table.rows.allSatisfy { $0.allotment == nil })
    }

    @Test func podUsageGoesBeforeAgeWithPercentagesOfRequestsAndLimits() throws {
        let table = try ResourceTable(json: try fixture("pods-table-objects"))
        let merged = table.adding(usage: try Metrics.usage(json: try fixture("pod-metrics")), for: .pod)

        #expect(merged.columns.map(\.name) == ["Name", "Ready", "Status", "Restarts", "CPU", "MEM", "%CPU/R", "%CPU/L", "%MEM/R", "%MEM/L", "Age", "IP"])
        #expect(merged.columns.filter { $0.isWide }.map(\.name) == ["%CPU/R", "%MEM/R", "IP"])
        #expect(merged.rows[0].cells.map(\.text) == ["checkout-api-7d9f8b6c4-m8wzn", "2/2", "Running", "0", "250m", "311Mi", "71%", "21%", "69%", "27%", "6d", "10.244.1.14"])
        // No limits: the limit percentages are empty.
        #expect(merged.rows[1].cells[4...9].map(\.text) == ["1210m", "2048Mi", "121%", "", "100%", ""])
        // No metrics yet: every usage cell is empty.
        #expect(merged.rows[2].cells[4...9].allSatisfy { $0 == .empty })
    }

    @Test func nodeUsageIsAPercentageOfAllocatable() throws {
        let json = Data("""
            {"columnDefinitions":[{"name":"Name"},{"name":"Status"},{"name":"Roles"},{"name":"Age"},{"name":"Version"}],
             "rows":[{"cells":["ip-10-0-1-42","Ready","<none>","61d","v1.33.2"],
                      "object":{"kind":"Node","metadata":{"name":"ip-10-0-1-42","uid":"n1"},
                                "status":{"allocatable":{"cpu":"4","memory":"16Gi","pods":"110"}}}}]}
            """.utf8)
        let merged = try ResourceTable(json: json).adding(usage: try Metrics.usage(json: try fixture("node-metrics")), for: .node)
        #expect(merged.columns.map(\.name) == ["Name", "Status", "Roles", "CPU", "MEM", "%CPU", "%MEM", "Age", "Version"])
        #expect(merged.rows[0].cells.map(\.text) == ["ip-10-0-1-42", "Ready", "<none>", "1835m", "6144Mi", "46%", "38%", "61d", "v1.33.2"])
    }

    @Test func usageColumnsSortByTheirValues() throws {
        let table = try ResourceTable(json: try fixture("pods-table-objects"))
        let merged = table.adding(usage: try Metrics.usage(json: try fixture("pod-metrics")), for: .pod)
        #expect(merged.sortedRows(by: TableSort(column: "CPU", ascending: false)).map(\.name).prefix(2) == ["ledger-0", "checkout-api-7d9f8b6c4-m8wzn"])
        #expect(merged.sortedRows(by: TableSort(column: "MEM")).map(\.name).suffix(2) == ["checkout-api-7d9f8b6c4-m8wzn", "ledger-0"])
    }
}
