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
    let age: Int?
    /// The first columns that aren't already on the card, in the server's order. The server puts
    /// the columns that `kubectl get -o wide` adds last.
    let fields: [Field]

    /// Leaves out columns that are empty in every row.
    init(_ table: ResourceTable, limit: Int) {
        status = table.index(ofColumn: "Status") ?? table.index(ofColumn: "Phase")
        age = table.index(ofColumn: "Age")
        let used = [table.index(ofColumn: "Name"), status, age]
        fields = Array(
            table.columns.indices.lazy
                .filter { !used.contains($0) }
                .map { index in
                    let longest = table.rows.lazy.map { $0.cells[safe: index]?.text ?? "" }.max { $0.count < $1.count } ?? ""
                    return Field(column: index, name: table.columns[index].name, longest: longest)
                }
                .filter { !$0.longest.isEmpty }
                .prefix(limit))
    }
}
