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
                Label {
                    HStack {
                        Text("Port-Forwards")
                        Spacer()
                        if !model.app.forwards.forwards.isEmpty {
                            Text("\(model.app.forwards.forwards.count)").font(Theme.keycap).foregroundStyle(.secondary)
                        }
                    }
                } icon: {
                    Image(systemName: "arrow.left.arrow.right")
                }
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
        .modifier(SidebarListStyle())
        .overlay {
            if model.types.isEmpty, case .connecting = model.connection {
                ProgressView()
            }
        }
    }

    private var selection: Binding<Destination?> {
        Binding(get: { model.destination }, set: { destination in
            if let destination { Task { await model.show(destination) } }
        })
    }

    private func row(_ type: ResourceType) -> some View {
        let pinned = model.app.settings.pinnedTypes.contains(type.id)
        return Label {
            HStack {
                Text(type.title).lineLimit(1).truncationMode(.tail)
                Spacer()
                if let short = type.shortNames.first {
                    Text(short).font(Theme.keycap).foregroundStyle(.tertiary)
                }
            }
        } icon: {
            Image(systemName: Self.symbol(for: type))
        }
        .tag(Destination.resource(type))
        .help(type.group.isEmpty ? type.resource : "\(type.resource).\(type.group)")
        .contextMenu {
            Button(pinned ? "Unpin" : "Pin") { model.app.settings.togglePin(type.id) }
        }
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

/// The sidebar list style, except when rendering snapshots: the offscreen renderer draws
/// nothing for a sidebar-style list, so snapshots use the inset style.
private struct SidebarListStyle: ViewModifier {
    @Environment(\.rendersOffscreen) private var rendersOffscreen

    func body(content: Content) -> some View {
        if rendersOffscreen {
            content.listStyle(.inset)
        } else {
            content.listStyle(.sidebar)
        }
    }
}

extension EnvironmentValues {
    /// True while `Snapshots` renders a view to a file.
    @Entry var rendersOffscreen = false
}
