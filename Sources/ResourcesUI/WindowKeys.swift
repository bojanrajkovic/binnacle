import StateKit
import SwiftUI

extension View {
    /// Handles k9s keys for a window: the table's single-letter actions, and on a detail page
    /// also Esc to go back and the arrow keys to step through rows.
    public func windowKeys(_ model: WindowModel) -> some View {
        onKeyPress(phases: .down) { press in
            // Command shortcuts belong to the menu bar.
            guard !press.modifiers.contains(.command) else { return .ignored }
            if press.key == .escape {
                if model.detail != nil {
                    model.perform(.back)
                    return .handled
                }
                if !model.filterText.isEmpty {
                    model.perform(.clearFilter)
                    return .handled
                }
                return .ignored
            }
            // The table moves its own selection with the arrow keys; a detail page has no rows.
            if model.detail != nil, press.key == .downArrow || press.key == .upArrow {
                model.perform(press.key == .downArrow ? .moveDown : .moveUp)
                return .handled
            }
            // With Control held, `characters` is a control code, so the key itself is read.
            let control = press.modifiers.contains(.control)
            guard let character = control ? press.key.character : press.characters.first,
                  let action = WindowAction.forKey(character, control: control) else { return .ignored }
            model.perform(action)
            return .handled
        }
    }
}
