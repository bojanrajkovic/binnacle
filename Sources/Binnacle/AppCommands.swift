import StateKit
import SwiftUI

/// The menu bar. Every k9s key also has a menu item here, so each action can be found without
/// knowing its key, and remapped in System Settings.
struct AppCommands: Commands {
    @FocusedValue(\.windowModel) private var model

    var body: some Commands {
        CommandGroup(after: .toolbar) {
            item(.focusCommand, key: "k")
            item(.focusFilter, key: "f")
            item(.reload, key: "r")
            Divider()
            item(.toggleInspector, key: "i", modifiers: [.command, .option])
        }

        CommandMenu("Resource") {
            item(.describe, key: "1")
            item(.yaml, key: "2")
            item(.logs, key: "3")
            item(.events, key: "4")
            Divider()
            item(.portForward, key: "f", modifiers: [.command, .shift])
            item(.scale, key: "s", modifiers: [.command, .shift])
            item(.restart, key: "r", modifiers: [.command, .shift])
            item(.delete, key: .delete, modifiers: [.command])
        }

        CommandMenu("Context") {
            if let model {
                ForEach(model.app.contexts) { context in
                    Toggle(context.name, isOn: Binding(
                        get: { model.context == context },
                        set: { if $0 { Task { await model.connect(to: context) } } }))
                }
                Divider()
                if let context = model.context {
                    Toggle("Read-Only", isOn: Binding(
                        get: { model.app.settings.isReadOnly(context.name) },
                        set: { model.app.settings.setReadOnly($0, context: context.name) }))
                }
                Button("Port-Forwards") { Task { await model.show(.forwards) } }
                    .keyboardShortcut("p", modifiers: [.command, .shift])
            }
        }
    }

    private func item(_ action: WindowAction, key: KeyEquivalent, modifiers: EventModifiers = .command) -> some View {
        Button(action.title) { model?.perform(action) }
            .keyboardShortcut(key, modifiers: modifiers)
            .disabled(model.map { !$0.isEnabled(action) } ?? true)
    }
}
