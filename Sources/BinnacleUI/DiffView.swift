import KubeKit
import SwiftUI

/// The changed lines, with a divider between distant changes. Long lines wrap.
public struct DiffView: View {
    let diff: LineDiff?

    public init(diff: LineDiff?) {
        self.diff = diff
    }

    public var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                // Join the hunks into one list so every row has a unique ID, because a lazy stack
                // skips rows with repeated IDs. Each nil becomes a divider between two hunks.
                let rows = Array((diff?.hunks ?? []).map { $0.map(Optional.some) }.joined(separator: [nil]))
                ForEach(rows.indices, id: \.self) { index in
                    if let line = rows[index] {
                        row(line)
                    } else {
                        Divider().padding(.vertical, Theme.rowSpacing)
                    }
                }
            }
            .padding(.vertical, Theme.rowSpacing)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.quinary, in: RoundedRectangle(cornerRadius: 6))
    }

    private func row(_ line: LineDiff.Line) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(line.change.sign).foregroundStyle(line.change.color)
            Text(line.text).textSelection(.enabled)
        }
        .font(Theme.code)
        .padding(.horizontal, Theme.pagePadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(line.change == .unchanged ? .clear : line.change.color.opacity(0.15))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(line.change.label + line.text)
    }
}

extension LineDiff.Line.Change {
    /// The sign repeats what the color shows, for people who can't tell the colors apart.
    fileprivate var sign: String {
        switch self {
        case .unchanged: " "
        case .removed: "−"
        case .added: "+"
        }
    }

    fileprivate var color: Color {
        switch self {
        case .unchanged: .secondary
        case .removed: .red
        case .added: .green
        }
    }

    fileprivate var label: String {
        switch self {
        case .unchanged: ""
        case .removed: "Removed: "
        case .added: "Added: "
        }
    }
}
