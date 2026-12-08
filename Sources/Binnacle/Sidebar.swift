import BinnacleUI
import KubeKit
import StateKit
import SwiftUI

/// The resource types the cluster serves: pinned ones first, then every API group.
struct Sidebar: View {
    @Bindable var model: WindowModel
    /// API groups start collapsed, except core and apps, because a cluster with many CRDs has
    /// dozens of groups.
    @State private var expanded: Set<String> = ["core", "apps"]

    var body: some View {
        List(selection: selection) {
            Section("Pinned") {
                ForEach(model.pinnedTypes) { type in row(type) }
                Label("Port-Forwards", systemImage: "arrow.left.arrow.right")
                    .badge(model.app.forwards.forwards.count)
                    .tag(Destination.forwards)
            }

            ForEach(model.groups) { group in
                Section(group.name, isExpanded: Binding(
                    get: { expanded.contains(group.name) },
                    set: { if $0 { expanded.insert(group.name) } else { expanded.remove(group.name) } })
                ) {
                    ForEach(group.types) { type in row(type) }
                }
            }
        }
        .listStyle(.sidebar)
        .overlay {
            if model.types.isEmpty, case .connecting = model.connection {
                ProgressView()
            }
        }
    }

    private var selection: Binding<Destination?> {
        // Inside a scope, the type the user started from stays selected.
        Binding(get: { model.sidebarDestination }, set: { destination in
            if let destination { Task { await model.show(destination) } }
        })
    }

    private func row(_ type: ResourceType) -> some View {
        let pinned = model.app.settings.pinnedTypes.contains(type.id)
        let count = model.counts[type.id]
        return Label {
            Text(type.title).lineLimit(1).truncationMode(.tail)
        } icon: {
            Image(systemName: Self.symbol(for: type))
        }
        .badge(Self.badge(count))
        .tag(Destination.resource(type))
        .help(type.group.isEmpty ? type.resource : "\(type.resource).\(type.group)")
        .contextMenu {
            Button(pinned ? "Unpin" : "Pin") { Task { await model.togglePin(type) } }
        }
    }

    /// Returns the type's row count, orange when a row needs attention, or nil when the type has
    /// no rows. The count includes healthy rows, so it doesn't use the red badge style, which
    /// reads as a count of alerts.
    private static func badge(_ count: TypeCount?) -> Text? {
        guard let count, count.rows > 0 else { return nil }
        let text = Text(count.rows, format: .number)
        return count.needsAttention ? text.foregroundStyle(.orange) : text
    }

    private static func symbol(for type: ResourceType) -> String {
        switch type.kind {
        case "Pod": "cube"
        case "Deployment", "ReplicaSet": "square.stack.3d.up"
        case "StatefulSet": "square.stack.3d.down.right"
        case "DaemonSet": "square.grid.3x3"
        case "Job", "CronJob": "clock.arrow.2.circlepath"
        case "Service": "point.3.connected.trianglepath.dotted"
        case "Ingress": "arrow.down.right.and.arrow.up.left"
        case "ConfigMap": "doc.text"
        case "Secret": "key"
        case "Node": "server.rack"
        case "Namespace": "square.dashed"
        case "Event": "bell"
        case "PersistentVolume", "PersistentVolumeClaim": "externaldrive"
        default: type.group.contains(".") && !type.group.hasSuffix(".k8s.io") ? "puzzlepiece.extension" : "shippingbox"
        }
    }
}
