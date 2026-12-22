import BinnacleUI
import GhosttyTerminal
import KubeKit
import StateKit
import SwiftUI

/// The Shell tab: a terminal attached to a shell in a container, with pickers for the pod and
/// container.
public struct ShellView: View {
    @Bindable var model: ShellModel
    /// False while the page shows another tab. The view stays in place so the terminal keeps its
    /// screen, but the terminal stops drawing.
    let isVisible: Bool
    @State private var terminal: ShellTerminal?

    public init(model: ShellModel, isVisible: Bool) {
        self.model = model
        self.isVisible = isVisible
    }

    public var body: some View {
        VStack(spacing: 0) {
            controls
            Divider()
            if let problem = model.problem {
                ContentUnavailableView("Can't open a shell", systemImage: "terminal", description: Text(problem))
            } else if let terminal, model.connection != nil || model.ended != nil {
                // After a shell ends, the view still shows its last screen. While a new shell
                // connects, a spinner replaces the previous shell's screen.
                // A new view per terminal, so each new terminal picks up the light or dark theme
                // when it appears.
                TerminalSurfaceView(context: terminal.state)
                    .id(ObjectIdentifier(terminal))
                    .onReceive(terminal.state.$isFocused) { model.terminalHasFocus = $0 }
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: model.connectionID) { await run() }
        .onChange(of: isVisible, initial: true) { _, visible in
            terminal?.state.isSurfaceVisible = visible
            // Focus the terminal so typing goes to the shell instead of the window's single-key
            // shortcuts.
            if visible { terminal?.state.requestFocus() }
        }
    }

    private var controls: some View {
        HStack(spacing: Theme.pagePadding) {
            if model.pods.count > 1 {
                Picker("Pod", selection: $model.pod) {
                    ForEach(model.pods) { pod in Text(pod.name).tag(PodInfo.ID?.some(pod.id)) }
                }
                .fixedSize()
                .disabled(model.readOnly != nil)
            }
            if model.containers.count > 1 {
                Picker("Container", selection: Binding(get: { model.activeContainer }, set: { model.container = $0 })) {
                    ForEach(model.containers, id: \.self) { name in Text(name).tag(String?.some(name)) }
                }
                .fixedSize()
                .disabled(model.readOnly != nil)
            }
            Spacer()
            if let note = model.note {
                Text(note).foregroundStyle(.secondary).lineLimit(1).help(note)
            }
            if model.canReconnect {
                Button("Reconnect") { Task { await model.reconnect() } }
            }
        }
        .controlSize(.small)
        .padding(.horizontal, Theme.pagePadding)
        .frame(height: 34)
    }

    /// Creates a terminal for the current connection, runs it, and passes the shell's exit status
    /// to `ShellModel.end`. An ended shell's terminal stays on screen until the next connection.
    private func run() async {
        guard let connection = model.connection else { return }
        let id = model.connectionID
        let attached = ShellTerminal(connection: connection)
        attached.state.isSurfaceVisible = isVisible
        terminal = attached
        if isVisible { attached.state.requestFocus() }
        let status = await attached.run()
        model.end(status, connection: id)
    }
}

/// A terminal screen that shows a shell connection's output and sends the shell keystrokes and
/// resizes.
@MainActor
final class ShellTerminal {
    let state: TerminalViewState
    private let session: InMemoryTerminalSession
    private let connection: any ExecConnection
    private let outgoing: AsyncStream<Data>
    private let continuation: AsyncStream<Data>.Continuation

    init(connection: any ExecConnection) {
        self.connection = connection
        let (outgoing, continuation) = AsyncStream.makeStream(of: Data.self)
        self.outgoing = outgoing
        self.continuation = continuation
        // The terminal calls `write` and `resize` on its own thread. One `AsyncStream` queues
        // both, so the frames reach the shell in order.
        session = InMemoryTerminalSession(
            write: { continuation.yield(ExecFrame.input($0)) },
            resize: { continuation.yield(ExecFrame.resize(columns: Int($0.columns), rows: Int($0.rows))) })
        state = TerminalViewState(controller: TerminalController {
            // Let Option type characters such as an em dash. By default, Ghostty treats Option
            // as Alt.
            $0.withCustom("macos-option-as-alt", "false")
            // Ghostty's default bindings handle Command shortcuts such as ⌘[, ⌘K, ⌘1–⌘9, and
            // ⌘, (Settings) before they reach the menu bar. Clear them all and bind only copy,
            // paste, and select all.
            $0.withCustom("keybind", "clear")
            $0.withCustom("keybind", "super+c=copy_to_clipboard")
            $0.withCustom("keybind", "super+v=paste_from_clipboard")
            $0.withCustom("keybind", "super+a=select_all")
        })
        state.configuration = TerminalSurfaceOptions(backend: .inMemory(session))
    }

    /// Sends keystrokes and resizes to the shell and writes the shell's output to the screen
    /// until the shell ends. Returns the shell's exit status, or nil when the connection closed
    /// without sending a `Status`.
    func run() async -> ExecStatus? {
        let connection = connection
        let outgoing = outgoing
        let sender = Task {
            for await message in outgoing { try? await connection.send(message) }
        }
        defer {
            sender.cancel()
            continuation.finish()
        }
        do {
            while !Task.isCancelled {
                switch try await connection.receive() {
                case .output(let data), .errorOutput(let data): session.receive(data)
                case .status(let status): return status
                case nil: continue
                }
            }
        } catch {}
        return nil
    }
}
