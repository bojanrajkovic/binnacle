import Foundation

/// A list of objects as the API server prints it: the columns and cells `kubectl get` shows.
///
/// The server builds the table, so custom resources get the columns their CRD declares and
/// built-in kinds get the ones kubectl users know.
public struct ResourceTable: Sendable, Equatable {
    public struct Column: Sendable, Equatable, Identifiable {
        public let name: String
        /// 0 for a column `kubectl get` shows by default. Higher numbers are the `-o wide` columns.
        public let priority: Int
        public var id: String { name }

        public init(name: String, priority: Int = 0) {
            self.name = name
            self.priority = priority
        }
    }

    public struct Row: Sendable, Equatable, Identifiable {
        /// The object's UID, or namespace and name when the server sends no metadata.
        public let id: String
        public let name: String
        public let namespace: String?
        public let created: Date?
        /// One value per column, in column order.
        public let cells: [Cell]

        public init(id: String, name: String, namespace: String?, created: Date?, cells: [Cell]) {
            self.id = id
            self.name = name
            self.namespace = namespace
            self.created = created
            self.cells = cells
        }
    }

    public enum Cell: Sendable, Hashable {
        case text(String)
        case number(Double)
        case empty

        public var text: String {
            switch self {
            case .text(let value): value
            case .number(let value): value == value.rounded() ? String(Int(value)) : String(value)
            case .empty: ""
            }
        }
    }

    public var columns: [Column]
    public var rows: [Row]

    public init(columns: [Column], rows: [Row]) {
        self.columns = columns
        self.rows = rows
    }

    public static let empty = ResourceTable(columns: [], rows: [])

    /// The `Accept` header that asks the API server for a table.
    public static let acceptHeader = "application/json;as=Table;v=v1;g=meta.k8s.io"

    /// Decodes a `meta.k8s.io/v1` Table. Throws `DecodingError` when the body is some other object.
    public init(json: Data) throws {
        let wire = try JSONDecoder().decode(Wire.self, from: json)
        columns = wire.columnDefinitions.map { Column(name: $0.name, priority: $0.priority ?? 0) }
        rows = wire.rows.map { row in
            let metadata = row.object?.metadata
            let name = metadata?.name ?? row.cells.first?.text ?? ""
            return Row(
                id: metadata?.uid ?? [metadata?.namespace, name].compactMap(\.self).joined(separator: "/"),
                name: name,
                namespace: metadata?.namespace,
                created: metadata?.creationTimestamp.flatMap { try? Date($0, strategy: .iso8601) },
                cells: row.cells)
        }
    }

    public func index(ofColumn name: String) -> Int? {
        columns.firstIndex { $0.name.caseInsensitiveCompare(name) == .orderedSame }
    }

    private struct Wire: Decodable {
        struct ColumnDefinition: Decodable {
            let name: String
            let priority: Int?
        }
        struct Row: Decodable {
            let cells: [Cell]
            let object: Object?
        }
        struct Object: Decodable {
            let metadata: Metadata?
        }
        struct Metadata: Decodable {
            let name: String?
            let namespace: String?
            let uid: String?
            let creationTimestamp: String?
        }
        let columnDefinitions: [ColumnDefinition]
        let rows: [Row]

        enum CodingKeys: CodingKey { case columnDefinitions, rows }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            columnDefinitions = try container.decode([ColumnDefinition].self, forKey: .columnDefinitions)
            // The server sends `"rows": null` for an empty list.
            rows = try container.decodeIfPresent([Row].self, forKey: .rows) ?? []
        }
    }
}

extension ResourceTable.Cell: Decodable {
    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .empty
        } else if let number = try? container.decode(Double.self) {
            self = .number(number)
        } else if let text = try? container.decode(String.self) {
            self = .text(text)
        } else if let flag = try? container.decode(Bool.self) {
            self = .text(flag ? "true" : "false")
        } else {
            // A CRD column can point at an array or object. Show that it holds something.
            self = .text("…")
        }
    }
}

// MARK: - Sorting

/// Which column a table is sorted by.
public struct TableSort: Sendable, Equatable {
    public var column: String
    public var ascending: Bool

    public init(column: String, ascending: Bool = true) {
        self.column = column
        self.ascending = ascending
    }
}

extension ResourceTable {
    /// Returns the rows in sorted order.
    ///
    /// The Age column sorts by creation time, because its cells are text such as "6d" and "41m".
    /// Other columns compare numbers as numbers and text the way Finder does, so "pod-2" comes
    /// before "pod-10". Rows that tie keep their order by name.
    public func sortedRows(by sort: TableSort?) -> [Row] {
        guard let sort, let index = index(ofColumn: sort.column) else { return rows }
        let byAge = sort.column.caseInsensitiveCompare("Age") == .orderedSame

        func ordered(_ left: Row, _ right: Row) -> ComparisonResult {
            if byAge, let leftDate = left.created, let rightDate = right.created, leftDate != rightDate {
                // A younger object has a later creation time and a smaller age.
                return leftDate > rightDate ? .orderedAscending : .orderedDescending
            }
            switch (left.cells[safe: index] ?? .empty, right.cells[safe: index] ?? .empty) {
            case (.number(let leftValue), .number(let rightValue)) where leftValue != rightValue:
                return leftValue < rightValue ? .orderedAscending : .orderedDescending
            case (let leftCell, let rightCell):
                return leftCell.text.localizedStandardCompare(rightCell.text)
            }
        }

        return rows.sorted { left, right in
            switch ordered(left, right) {
            case .orderedAscending: sort.ascending
            case .orderedDescending: !sort.ascending
            case .orderedSame: left.name.localizedStandardCompare(right.name) == .orderedAscending
            }
        }
    }
}

extension Array {
    /// The element at an index, or nil when the index is out of range.
    public subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
