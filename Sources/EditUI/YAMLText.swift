import BinnacleUI
import Highlightr
import SwiftUI

/// Read-only YAML that the user can select and scroll. The text appears without colors until
/// the colored text is ready, because coloring a long object is slow.
public struct YAMLText: View {
    let yaml: String
    @Environment(\.colorScheme) private var scheme
    @State private var colored: (input: Input, text: AttributedString)?

    private struct Input: Hashable {
        let yaml: String
        let isDark: Bool
    }

    public init(_ yaml: String) {
        self.yaml = yaml
    }

    public var body: some View {
        let input = Input(yaml: yaml, isDark: scheme == .dark)
        ScrollView([.vertical, .horizontal]) {
            Text(text(for: input))
                .font(Theme.code)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(Theme.pagePadding)
        }
        // Text that's smaller than the view would otherwise be centered.
        .defaultScrollAnchor(.topLeading, for: .alignment)
        .task(id: input) {
            let text = await YAMLColors.shared.color(input.yaml, isDark: input.isDark)
            if let text, !Task.isCancelled { colored = (input, text) }
        }
    }

    private func text(for input: Input) -> AttributedString {
        // After a switch between light and dark mode, the old colors stay until the new ones are ready.
        if let colored, colored.input.yaml == input.yaml { return colored.text }
        return AttributedString(input.yaml)
    }
}

/// Colors YAML off the main thread.
private actor YAMLColors {
    static let shared = YAMLColors()
    /// Lazy, so the first `color` call loads Highlightr off the main thread too.
    private lazy var highlightr = Highlightr()

    /// Returns nil if Highlightr fails or changes the text.
    func color(_ yaml: String, isDark: Bool) -> AttributedString? {
        guard !Task.isCancelled, let highlightr else { return nil }
        highlightr.setTheme(to: YAMLHighlighting.theme(isDark: isDark))
        guard let highlighted = highlightr.highlight(yaml, as: "yaml"), highlighted.string == yaml, !Task.isCancelled else { return nil }
        var result = AttributedString()
        highlighted.enumerateAttribute(.foregroundColor, in: NSRange(location: 0, length: highlighted.length)) { color, range, _ in
            var run = AttributedString(highlighted.attributedSubstring(from: range).string)
            if let color = color as? RPColor { run.foregroundColor = Color(color) }
            result += run
        }
        return result
    }
}
