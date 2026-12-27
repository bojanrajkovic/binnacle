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
            // No shortcut: a ⌃W menu shortcut would fire in the Shell tab, where ⌃W deletes a word.
            Toggle(WindowAction.toggleWide.title, isOn: Binding(
                get: { model?.isWide ?? false },
                set: { _ in model?.perform(.toggleWide) }))
                .disabled(model.map { !$0.isEnabled(.toggleWide) } ?? true)
        }

        CommandMenu("Resource") {
            // No shortcuts: ⌘↓ and ⌘↑ move the cursor in the filter and the palette, and a menu
            // shortcut would take them first. The table handles Return, Esc, and ⇧J itself.
            Button(WindowAction.open.title) { model?.perform(.open) }
                .disabled(model.map { !$0.isEnabled(.open) } ?? true)
            Button(WindowAction.up.title) { model?.perform(.up) }
                .disabled(model.map { !$0.isEnabled(.up) } ?? true)
            Button(WindowAction.jumpToOwner.title) { model?.perform(.jumpToOwner) }
                .disabled(model.map { !$0.isEnabled(.jumpToOwner) } ?? true)
            Divider()
            item(.describe, key: "1")
            item(.yaml, key: "2")
            item(.events, key: "3")
            item(.logs, key: "4")
            item(.shell, key: "5")
            item(.back, key: "[")
            item(.edit, key: "e", modifiers: [.command, .shift])
            Divider()
            item(.moveDown, key: .downArrow, modifiers: [.command, .option])
            item(.moveUp, key: .upArrow, modifiers: [.command, .option])
            Divider()
            item(.portForward, key: "f", modifiers: [.command, .shift])
            // No shortcut: ⇧⌘T is the standard one for showing the tab bar.
            Button(WindowAction.transfer.title) { model?.perform(.transfer) }
                .disabled(model.map { !$0.isEnabled(.transfer) } ?? true)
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
        Button(model?.title(of: action) ?? action.title) { model?.perform(action) }
            .keyboardShortcut(key, modifiers: modifiers)
            .disabled(model.map { !$0.isEnabled(action) } ?? true)
    }
}
