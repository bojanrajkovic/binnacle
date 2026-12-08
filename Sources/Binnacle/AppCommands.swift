import StateKit
import SwiftUI

/// The menu bar. Each action on an object has a menu item, so you can find it without knowing
/// its key and remap it in System Settings.
struct AppCommands: Commands {
    @FocusedValue(\.windowModel) private var model

    var body: some Commands {
        CommandGroup(after: .toolbar) {
            item(.focusCommand, key: "k")
            item(.focusFilter, key: "f")
            item(.reload, key: "r")
        }

        CommandMenu("Resource") {
            // Finder's shortcuts for opening a folder and going to the enclosing one.
            item(.open, key: .downArrow)
            item(.up, key: .upArrow)
            Divider()
            item(.describe, key: "1")
            item(.yaml, key: "2")
            item(.events, key: "3")
            item(.logs, key: "4")
            item(.shell, key: "5")
            item(.back, key: "[")
            Divider()
            item(.moveDown, key: .downArrow, modifiers: [.command, .option])
            item(.moveUp, key: .upArrow, modifiers: [.command, .option])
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
