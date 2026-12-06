import AppKit
import BinnacleUI
import KubeKit
import StateKit
import SwiftUI

/// The app's running port-forwards, from every window and context.
public struct ForwardsView: View {
    let store: ForwardStore

    public init(store: ForwardStore) {
        self.store = store
    }

    public var body: some View {
        if store.forwards.isEmpty {
            ContentUnavailableView {
                Label("No port-forwards", systemImage: "arrow.left.arrow.right")
            } description: {
                Text("Select a pod or service and press ⇧F to forward one of its ports to this Mac.")
            }
        } else {
            // The Traffic column and the buttons come before Namespace and Context, so they stay
            // visible in an 800-point window with the sidebar open.
            Table(store.forwards) {
                TableColumn("Local") { forward in
                    Text(forward.localAddress).font(Theme.data).textSelection(.enabled)
                }
                .width(min: 110, ideal: 120, max: 180)
                TableColumn("Target") { forward in
                    Text("\(forward.target.title):\(forward.remotePort)").font(Theme.data).lineLimit(1).truncationMode(.middle)
                }
                .width(min: 110, ideal: 130)
                TableColumn("Traffic") { forward in
                    traffic(forward.counters)
                }
                .width(min: 130, ideal: 150)
                TableColumn("") { forward in
                    HStack(spacing: Theme.rowSpacing) {
                        if let url = forward.localURL {
                            Button("Open", systemImage: "safari") { NSWorkspace.shared.open(url) }
                                .help("Open \(forward.localAddress) in the browser")
                        }
                        Button("Stop", systemImage: "stop.circle", role: .destructive) { store.stop(forward.id) }
                            .help("Stop forwarding")
                    }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                }
                .width(64)
                TableColumn("Namespace") { forward in
                    Text(forward.target.namespace ?? "").font(Theme.data).foregroundStyle(.secondary)
                }
                .width(min: 80, ideal: 110)
                TableColumn("Context") { forward in
                    Text(forward.context).font(Theme.data).foregroundStyle(.secondary).lineLimit(1)
                }
                .width(min: 80, ideal: 120)
            }
        }
    }

    @ViewBuilder
    private func traffic(_ counters: PortForwarder.Counters) -> some View {
        if let problem = counters.lastError {
            Label(problem, systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .lineLimit(1)
                .help(problem)
        } else {
            let style = ByteCountFormatStyle(style: .binary, spellsOutZero: false)
            Text("↓ \(Int64(counters.bytesIn).formatted(style))  ↑ \(Int64(counters.bytesOut).formatted(style))")
                .font(Theme.data)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }
}

/// Asks which port to forward and which local port to listen on.
public struct StartForwardSheet: View {
    let target: ObjectRef
    let loadPorts: () async throws -> [ForwardPort]
    let start: (_ remotePort: Int, _ localPort: Int) async throws -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var ports: [ForwardPort] = []
    @State private var remotePort: Int?
    /// The remote port the user types when the pod declares no ports.
    @State private var typedPort = ""
    @State private var localPort = ""
    @State private var problem: String?
    @State private var isStarting = false
    @State private var takesTypedPort = false

    public init(
        target: ObjectRef, loadPorts: @escaping () async throws -> [ForwardPort],
        start: @escaping (_ remotePort: Int, _ localPort: Int) async throws -> Void
    ) {
        self.target = target
        self.loadPorts = loadPorts
        self.start = start
    }

    public var body: some View {
        Form {
            Section {
                if takesTypedPort {
                    TextField("Port", text: $typedPort, prompt: Text("The port the container listens on"))
                } else {
                    Picker("Port", selection: $remotePort) {
                        ForEach(ports) { port in Text(port.title).tag(Int?.some(port.number)) }
                    }
                    .disabled(ports.isEmpty)
                }
                TextField("Local port", text: $localPort, prompt: Text("Same as the port"))
            } header: {
                Text("Forward \(target.title)")
            } footer: {
                Text(problem ?? "Binnacle listens on localhost. The forward stops when Binnacle quits.")
                    .foregroundStyle(problem == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(.red))
            }
        }
        .formStyle(.grouped)
        .frame(width: 400)
        .fixedSize(horizontal: false, vertical: true)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button("Forward") { Task { await submit() } }.disabled((remotePort == nil && !takesTypedPort) || isStarting)
            }
        }
        .task {
            do {
                ports = try await loadPorts()
                remotePort = ports.first?.number
                // A pod forward accepts any port, declared or not, as `kubectl port-forward` does.
                // A service forward needs a port that the service declares.
                if ports.isEmpty, target.type.isService { problem = "\(target.title) declares no TCP ports." }
                takesTypedPort = ports.isEmpty && !target.type.isService
            } catch {
                problem = error.localizedDescription
            }
        }
    }

    private func submit() async {
        let remotePort = takesTypedPort ? Int(typedPort.trimmingCharacters(in: .whitespaces)) : remotePort
        guard let remotePort, (1...65535).contains(remotePort) else {
            problem = "The port must be a number from 1 to 65535."
            return
        }
        let trimmed = localPort.trimmingCharacters(in: .whitespaces)
        guard let local = trimmed.isEmpty ? remotePort : Int(trimmed), (1...65535).contains(local) else {
            problem = "The local port must be a number from 1 to 65535."
            return
        }
        isStarting = true
        defer { isStarting = false }
        do {
            try await start(remotePort, local)
            dismiss()
        } catch {
            problem = "Can't listen on port \(local): \(error.localizedDescription)"
        }
    }
}
