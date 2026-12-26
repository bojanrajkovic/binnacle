import Highlightr
import SwiftUI

/// Colors YAML as the user types.
///
/// `CodeAttributedString` recolors only the lines that change, so a line inside a multi-line string
/// can get the wrong colors. `YAMLHighlighting` recolors all the text after a pause in typing.
@MainActor
final class YAMLHighlighting {
    let storage = CodeAttributedString()
    private var isDark: Bool?
    private var font: RPFont?
    private var pause: Task<Void, Never>?

    init() {
        storage.language = "yaml"
    }

    /// Returns the name of the Highlightr theme for light or dark mode.
    nonisolated static func theme(isDark: Bool) -> String { isDark ? "xcode-dark" : "xcode" }

    func use(_ scheme: ColorScheme, font: RPFont) {
        guard isDark != (scheme == .dark) || self.font != font else { return }
        isDark = scheme == .dark
        self.font = font
        storage.highlightr.setTheme(to: Self.theme(isDark: scheme == .dark))
        storage.highlightr.theme.setCodeFont(font)
        recolor()
    }

    func textChanged() {
        pause?.cancel()
        pause = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            if !Task.isCancelled { self?.recolor() }
        }
    }

    /// Setting the language recolors all the text.
    private func recolor() {
        storage.language = "yaml"
    }
}
