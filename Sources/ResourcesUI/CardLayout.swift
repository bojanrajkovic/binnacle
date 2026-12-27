import KubeKit

/// Picks what each card in a list shows, from the columns the API server sends. Every card in the
/// list uses the same layout, so their fields line up.
struct CardLayout: Equatable {
    struct Field: Equatable, Identifiable {
        let column: Int
        let name: String
        /// The column's longest value. Each card reserves this much width for the field.
        let longest: String
        var id: Int { column }
        /// Whether the field is only as wide as its text. Longer fields, such as IPs and node
        /// names, share the card's remaining width.
        var isShort: Bool { max(longest.count, name.count) <= 8 }
    }

    /// The index of the Status column, or of the Phase column when the type has no Status.
    let status: Int?
    /// The index of the Age column, or of the Updated column on managed releases.
    let age: Int?
    /// The first columns that aren't already on the card, in the server's order. The server puts
    /// the columns that `kubectl get -o wide` adds last.
    let fields: [Field]

    /// Leaves out columns that have no value in any row. The API server sends `<none>` for some of
    /// them, such as a pod's Nominated Node.
    init(_ table: ResourceTable, limit: Int) {
        status = table.index(ofColumn: "Status") ?? table.index(ofColumn: "Phase")
        age = table.index(ofColumn: "Age") ?? table.index(ofColumn: "Updated")
        let used = [table.index(ofColumn: "Name"), status, age]
        fields = Array(
            table.columns.indices.lazy
                .filter { !used.contains($0) }
                .compactMap { index in
                    let values = Set(table.rows.map { $0.cells[safe: index]?.text ?? "" })
                    guard !values.isSubset(of: ["", "<none>"]) else { return nil }
                    let longest = values.max { ($0.count, $0) < ($1.count, $1) } ?? ""
                    return Field(column: index, name: table.columns[index].name, longest: longest)
                }
                .prefix(limit))
    }
}
