#if os(macOS)
import AppKit
import StateKit
import SwiftUI

extension View {
    /// Handles k9s keys for a window. On the table it handles the single-letter actions, and Esc
    /// clears the filter, then leaves a scope. On a detail page Esc goes back, and the arrow keys
    /// step through rows.
    public func windowKeys(_ model: WindowModel) -> some View {
        onKeyPress(phases: .down) { press in
            // The menu bar handles Command shortcuts.
            guard !press.modifiers.contains(.command) else { return .ignored }
            // SwiftUI offers keys to every focused ancestor, so typing in a text field inside the
            // page, such as the log filter, reaches this handler. The field keeps those keys.
            if let editor = NSApp.keyWindow?.firstResponder as? NSTextView, editor.isEditable { return .ignored }
            // While the shell's terminal has focus, ignore every key so Esc and letters reach
            // programs such as vim.
            if model.detail == .shell, model.shell.terminalHasFocus { return .ignored }
            // The page can have focus during an edit, such as while the server checks the draft.
            // This ignores every key except Esc, because the letter keys would run actions on the
            // object.
            if model.detail == .yaml, model.edit != nil {
                guard press.key == .escape else { return .ignored }
                model.cancelEdit()
                return .handled
            }
            if press.key == .escape {
                if model.detail != nil {
                    model.perform(.back)
                    return .handled
                }
                if model.isEnabled(.clearFilter) {
                    model.perform(.clearFilter)
                    return .handled
                }
                if model.isEnabled(.up) {
                    model.perform(.up)
                    return .handled
                }
                return .ignored
            }
            // The table handles the arrow keys itself. A detail page doesn't show rows, so this
            // turns the arrow keys into next and previous row. When a list on the page has focus,
            // such as a release's revisions, that list handles the arrow keys.
            if model.detail != nil, press.key == .downArrow || press.key == .upArrow {
                if NSApp.keyWindow?.firstResponder is NSTableView { return .ignored }
                model.perform(press.key == .downArrow ? .moveDown : .moveUp)
                return .handled
            }
            // With Control held, `characters` is a control code, so this reads `press.key` instead.
            let control = press.modifiers.contains(.control)
            guard let character = control ? press.key.character : press.characters.first,
                  let action = WindowAction.forKey(character, control: control, type: model.shownRef?.type) else { return .ignored }
            model.perform(action)
            return .handled
        }
    }
}
#endif
