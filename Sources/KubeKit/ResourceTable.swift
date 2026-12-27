import Foundation

/// A list of objects as the API server prints it: the columns and cells `kubectl get` shows.
///
/// The server builds the table, so custom resources get the columns their CRD declares and
/// built-in kinds get the ones kubectl users know.
public struct ResourceTable: Sendable, Equatable {
    public struct Column: Sendable, Equatable, Identifiable {
        public let name: String
        /// 0 for a column that shows by default. The server sets a higher number on the columns that
        /// `kubectl get -o wide` adds, and `adding(usage:for:)` sets 1 on `%CPU/R` and `%MEM/R`.
        public let priority: Int
        public var id: String { name }
        /// Whether the column starts hidden and shows in wide mode.
        public var isWide: Bool { priority > 0 }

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
        /// The object's `ownerReferences`. A Job's row lists the CronJob that created it.
        public let owners: [OwnerReference]
        /// One value per column, in column order.
        public let cells: [Cell]
        /// A pod's requests and limits or a node's allocatable resources. Set only when the table
        /// request includes `includeObject=Object`.
        public let allotment: Allotment?
        /// The labels and annotations that say which release the object belongs to, keyed by label
        /// or annotation name. On a Helm record, these are the labels that describe the revision.
        public let tags: [String: String]
        /// The object's type, in a table that mixes types. Nil when the table has one type.
        public let type: ResourceType?

        public init(
            id: String, name: String, namespace: String?, created: Date?, owners: [OwnerReference], cells: [Cell], allotment: Allotment? = nil,
            tags: [String: String] = [:], type: ResourceType? = nil
        ) {
            self.id = id
            self.name = name
            self.namespace = namespace
            self.created = created
            self.owners = owners
            self.cells = cells
            self.allotment = allotment
            self.tags = tags
            self.type = type
        }
    }

    public enum Cell: Sendable, Hashable {
        case text(String)
        case number(Double)
        /// An integer that `Double` could round.
        case largeInteger(Int)
        /// A number shown with its unit, such as `250m` or `83%`. It sorts by the number.
        case measured(Double, String)
        case empty

        public var text: String {
            switch self {
            case .text(let value): value
            case .number(let value): Int(exactly: value).map(String.init) ?? String(value)
            case .largeInteger(let value): String(value)
            case .measured(_, let text): text
            case .empty: ""
            }
        }

        /// The value to sort by, for cells that hold a number.
        public var value: Double? {
            switch self {
            case .number(let value), .measured(let value, _): value
            case .largeInteger(let value): Double(value)
            case .text, .empty: nil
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
        // A CRD can declare two columns with the same name, but the table finds columns by name,
        // ignoring case. This numbers the repeats, so the second "Status" becomes "Status (2)".
        var uses: [String: Int] = [:]
        columns = wire.columnDefinitions.map { definition in
            let count = uses[definition.name.lowercased(), default: 0] + 1
            uses[definition.name.lowercased()] = count
            return Column(name: count == 1 ? definition.name : "\(definition.name) (\(count))", priority: definition.priority ?? 0)
        }
        rows = wire.rows.map { row in
            let metadata = row.object?.metadata
            let name = metadata?.name ?? row.cells.first?.text ?? ""
            return Row(
                id: metadata?.uid ?? [metadata?.namespace, name].compactMap(\.self).joined(separator: "/"),
                name: name,
                namespace: metadata?.namespace,
                created: metadata?.creationTimestamp.flatMap { try? Date($0, strategy: .iso8601) },
                owners: metadata?.ownerReferences ?? [],
                cells: row.cells,
                allotment: row.object?.allotment,
                tags: metadata?.tags ?? [:])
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
        /// The row's object. With `includeObject=Object` it's the whole object, and the decoder
        /// reads a Pod's or Node's ``Allotment`` from it. Otherwise it contains only metadata.
        struct Object: Decodable {
            let metadata: Metadata?
            let allotment: Allotment?

            struct Spec: Decodable {
                struct Container: Decodable {
                    struct Resources: Decodable {
                        let requests: [String: String]?
                        let limits: [String: String]?
                    }
                    let resources: Resources?
                    let restartPolicy: String?
                }
                let containers: [Container]
                let initContainers: [Container]?
            }
            struct Status: Decodable {
                let allocatable: [String: String]
            }

            enum CodingKeys: CodingKey { case kind, metadata, spec, status }

            init(from decoder: Decoder) throws {
                let container = try decoder.container(keyedBy: CodingKeys.self)
                metadata = try container.decodeIfPresent(Metadata.self, forKey: .metadata)
                // The decoder reads an allotment only from Pods and Nodes, because other kinds'
                // spec and status have other shapes.
                switch try container.decodeIfPresent(String.self, forKey: .kind) {
                case "Pod":
                    let spec = try? container.decode(Spec.self, forKey: .spec)
                    // Sidecars are init containers that keep running, so their resources count
                    // alongside the app containers'.
                    let sidecars = spec?.initContainers?.filter { $0.restartPolicy == "Always" } ?? []
                    allotment = .pod(containers: ((spec?.containers ?? []) + sidecars).map {
                        (ComputeAmounts($0.resources?.requests), ComputeAmounts($0.resources?.limits))
                    })
                case "Node":
                    allotment = (try? container.decode(Status.self, forKey: .status)).map { .node(allocatable: ComputeAmounts($0.allocatable)) }
                default:
                    allotment = nil
                }
            }
        }
        struct Metadata: Decodable {
            let name: String?
            let namespace: String?
            let uid: String?
            let creationTimestamp: String?
            let ownerReferences: [OwnerReference]?
            let labels: [String: String]?
            let annotations: [String: String]?

            /// Keeps only what identifies a release, because an annotation such as
            /// `kubectl.kubernetes.io/last-applied-configuration` can hold a whole object.
            var tags: [String: String] {
                (labels ?? [:]).filter { Self.releaseLabels.contains($0.key) }
                    .merging((annotations ?? [:]).filter { Self.releaseAnnotations.contains($0.key) }) { label, _ in label }
            }

            private static let releaseLabels: Set = [
                "helm.sh/chart", "chart", "release", "app.kubernetes.io/instance", "app.kubernetes.io/managed-by",
                "helm.toolkit.fluxcd.io/name", "helm.toolkit.fluxcd.io/namespace", "owner", "name", "status", "version", "modifiedAt",
            ]
            private static let releaseAnnotations: Set = [
                "meta.helm.sh/release-name", "meta.helm.sh/release-namespace", "argocd.argoproj.io/tracking-id",
            ]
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
            // `Double` rounds whole numbers above 2^53, so decode those again as `Int`.
            if number.magnitude >= 0x1p53, let exact = try? container.decode(Int.self) {
                self = .largeInteger(exact)
            } else {
                self = .number(number)
            }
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
    /// Other columns compare numbers and quantities by value, so "500Mi" comes before "8Gi", and
    /// other text the way Finder does, so "pod-2" comes before "pod-10". Rows that tie keep their
    /// order by name.
    public func sortedRows(by sort: TableSort?) -> [Row] {
        guard let sort, let index = index(ofColumn: sort.column) else { return rows }
        let byAge = sort.column.caseInsensitiveCompare("Age") == .orderedSame

        func ordered(_ left: Row, _ right: Row) -> ComparisonResult {
            if byAge, let leftDate = left.created, let rightDate = right.created, leftDate != rightDate {
                // A younger object has a later creation time and a smaller age.
                return leftDate > rightDate ? .orderedAscending : .orderedDescending
            }
            let (leftCell, rightCell) = (left.cells[safe: index] ?? .empty, right.cells[safe: index] ?? .empty)
            // Text such as a PVC's "10Gi" capacity sorts by the quantity it names.
            switch (leftCell.value ?? Quantity.parse(leftCell.text), rightCell.value ?? Quantity.parse(rightCell.text)) {
            case (let leftValue?, let rightValue?) where leftValue != rightValue:
                return leftValue < rightValue ? .orderedAscending : .orderedDescending
            default:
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
