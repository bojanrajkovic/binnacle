import BinnacleUI
import KubeKit
import SwiftUI

/// The Describe tab: an object's key facts in labelled sections.
public struct DescribeView: View {
    let description: ObjectDescription

    public init(description: ObjectDescription) {
        self.description = description
    }

    public var body: some View {
        List {
            ForEach(description.sections) { section in
                Section(section.title) {
                    ForEach(section.rows, content: row)
                }
            }
        }
        .listStyle(.inset)
        .scrollContentBackground(.hidden)
    }

    private func row(_ row: ObjectDescription.Row) -> some View {
        #if os(macOS)
        LabeledContent {
            Text(row.value)
                .font(Theme.code)
                .textSelection(.enabled)
                .multilineTextAlignment(.trailing)
                .lineLimit(4)
        } label: {
            Text(row.label).lineLimit(1).truncationMode(.middle)
        }
        #else
        // Each value goes below its label. If they shared a line, long labels and values would wrap
        // at a different place in each row.
        VStack(alignment: .leading, spacing: 2) {
            Text(row.label).font(.subheadline).foregroundStyle(.secondary)
            Text(row.value).font(Theme.code).textSelection(.enabled)
        }
        #endif
    }
}

/// The Events tab: the events the cluster has recorded about an object, in the order the API server returns them.
public struct EventsView: View {
    let events: ResourceTable

    public init(events: ResourceTable) {
        self.events = events
    }

    public var body: some View {
        if events.rows.isEmpty {
            ContentUnavailableView("No events", systemImage: "calendar.badge.clock", description: Text("The cluster keeps events for about an hour."))
        } else {
            List(events.rows) { row in
                let type = cell(row, "Type")
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: Theme.rowSpacing) {
                        Image(systemName: type == "Warning" ? "exclamationmark.triangle.fill" : "info.circle")
                            .foregroundStyle(type == "Warning" ? .orange : .secondary)
                            .accessibilityLabel(type)
                        Text(cell(row, "Reason")).fontWeight(.medium).lineLimit(1)
                        Spacer()
                        Text(cell(row, "Last Seen")).font(Theme.code).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Text(cell(row, "Message"))
                        .font(Theme.code)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .lineLimit(6)
                }
                .listRowSeparator(.visible)
            }
            .listStyle(.inset)
            .scrollContentBackground(.hidden)
        }
    }

    private func cell(_ row: ResourceTable.Row, _ column: String) -> String {
        events.index(ofColumn: column).flatMap { row.cells[safe: $0]?.text } ?? ""
    }
}
