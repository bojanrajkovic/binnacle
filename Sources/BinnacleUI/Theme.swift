import KubeKit
import SwiftUI

/// Fonts, metrics, and colors every screen shares. Chrome uses the system's styles; only cluster
/// data (table cells, logs, YAML) is monospaced.
public enum Theme {
    /// Table cells and description values.
    public static let data = Font.system(.body, design: .monospaced)
    /// Logs and YAML, one step smaller so more fits on a line.
    public static let code = Font.system(.callout, design: .monospaced)
    public static let keycap = Font.system(.caption, design: .monospaced).weight(.medium)

    public static let sidebarMinWidth: CGFloat = 200
    public static let inspectorMinWidth: CGFloat = 340
    public static let inspectorIdealWidth: CGFloat = 440
    public static let rowSpacing: CGFloat = 6
    public static let pagePadding: CGFloat = 12
}

extension Health {
    /// Colors differ in lightness as well as hue, and each has its own symbol, so the states
    /// can be told apart without color.
    public var color: Color {
        switch self {
        case .healthy: .green
        case .pending: .orange
        case .failing: .red
        case .finished, .unknown: .secondary
        }
    }

    public var symbol: String {
        switch self {
        case .healthy: "circle.fill"
        case .pending: "triangle.fill"
        case .failing: "xmark.octagon.fill"
        case .finished: "checkmark.circle"
        case .unknown: "circle.dotted"
        }
    }

    public var label: String {
        switch self {
        case .healthy: "Healthy"
        case .pending: "Pending"
        case .failing: "Failing"
        case .finished: "Finished"
        case .unknown: "Unknown"
        }
    }
}

extension LogLevel {
    public var color: Color {
        switch self {
        case .error: .red
        case .warning: .orange
        case .normal: .primary
        }
    }
}

/// A key and what it does, for the hint bar: `l Logs`.
public struct KeyHint: View {
    let key: String
    let label: String

    public init(_ key: String, _ label: String) {
        self.key = key
        self.label = label
    }

    public var body: some View {
        HStack(spacing: 4) {
            Text(key)
                .font(Theme.keycap)
                .padding(.horizontal, 5)
                .padding(.vertical, 1)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 4))
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .lineLimit(1)
        .fixedSize()
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(label), key \(key)")
    }
}

/// Monospaced text the user can select and scroll, for YAML.
public struct CodeText: View {
    let text: String

    public init(_ text: String) {
        self.text = text
    }

    public var body: some View {
        ScrollView([.vertical, .horizontal]) {
            Text(text)
                .font(Theme.code)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(Theme.pagePadding)
        }
    }
}
