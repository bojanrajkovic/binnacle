import BinnacleUI
import KubeKit
import StateKit
import SwiftUI

/// The panel that `:` and ⌘K open over the table or the detail page. Return runs the command in
/// the field: a resource name, `ns <name>`, `ctx <name>`, or `pf`. As the user types, matching
/// resource types appear under the field.
///
/// It's a panel, not a toolbar field, because on macOS SwiftUI's `@FocusState` can't focus a text
/// field inside a toolbar item. In a narrow window, the toolbar also moves its items into the
/// overflow menu, where a shortcut can't focus them.
struct CommandPalette: View {
    @Bindable var model: WindowModel

    @State private var highlighted = 0
    @FocusState private var focused: Bool

    private var text: String { model.commandText ?? "" }
    private var completions: [ResourceType] { model.completions(for: text).compactMap { if case .type(let type) = $0 { type } else { nil } } }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Text(":").font(Theme.data).foregroundStyle(.tint)
                TextField("pods, deploy kube-system, ctx, ns", text: textBinding)
                    .textFieldStyle(.plain)
                    .font(Theme.data)
                    .focused($focused)
                    .onSubmit(submit)
                    .onKeyPress(.downArrow) { move(1) }
                    .onKeyPress(.upArrow) { move(-1) }
                    .onKeyPress(.escape) {
                        model.closeCommandPalette()
                        return .handled
                    }
                Text("esc").font(Theme.keycap).foregroundStyle(.tertiary)
            }
            .padding(.horizontal, Theme.pagePadding)
            .padding(.vertical, 10)

            if !completions.isEmpty {
                Divider()
                CompletionList(types: completions, highlighted: highlighted) { type in
                    model.commandText = type.resource
                    submit()
                }
            }
        }
        .frame(width: 480)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 14))
        .shadow(color: .black.opacity(0.15), radius: 16, y: 6)
        .padding(.top, Theme.pagePadding)
        .onChange(of: text) { _, _ in highlighted = 0 }
        // The palette closes when its field loses focus, such as after a click elsewhere or a
        // shortcut that focuses another view.
        .onChange(of: focused) { _, isFocused in
            if !isFocused, model.commandText != nil { model.closeCommandPalette() }
        }
        .onAppear { focused = true }
    }

    /// The text field writes its text once more as the palette closes. The binding drops writes
    /// while `commandText` is nil, because that last write would reopen the palette.
    private var textBinding: Binding<String> {
        Binding(get: { text }, set: { if model.commandText != nil { model.commandText = $0 } })
    }

    private func move(_ delta: Int) -> KeyPress.Result {
        guard !completions.isEmpty else { return .ignored }
        highlighted = min(max(highlighted + delta, 0), completions.count - 1)
        return .handled
    }

    private func submit() {
        var line = text
        // If the first word doesn't name a resource type, Return replaces it with the highlighted
        // completion and keeps the rest of the line, such as a namespace.
        if let type = completions[safe: highlighted], ResourceType.named(text.split(separator: " ").first.map(String.init) ?? "", in: model.types) == nil {
            let rest = text.split(separator: " ").dropFirst().joined(separator: " ")
            line = [type.id, rest].filter { !$0.isEmpty }.joined(separator: " ")
        }
        Task { await model.submitCommand(line) }
    }
}

extension View {
    /// Shows the command palette over the view while `commandText` is non-nil and `isActive` is
    /// true. The table and the detail page each apply this modifier, because an overlay on the
    /// `NavigationStack` draws under a pushed page. The table sets `isActive` to false while a
    /// detail page is open, so the window shows one palette.
    func commandPalette(_ model: WindowModel, isActive: Bool = true) -> some View {
        overlay(alignment: .top) {
            if isActive, model.commandText != nil { CommandPalette(model: model) }
        }
    }
}

/// The toolbar button that opens the command palette. In a narrow window, the toolbar moves the
/// button into its overflow menu, and the menu item opens the palette too.
struct CommandPaletteButton: View {
    let model: WindowModel

    var body: some View {
        Button {
            model.perform(.focusCommand)
        } label: {
            Label(WindowAction.focusCommand.title.replacingOccurrences(of: "…", with: ""), systemImage: "command")
                .labelStyle(.titleAndIcon)
        }
        .help("\(WindowAction.focusCommand.title) (: or ⌘K)")
    }
}

/// A list of the resource types that match the palette's text.
struct CompletionList: View {
    let types: [ResourceType]
    let highlighted: Int
    let choose: (ResourceType) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(types.enumerated()), id: \.element.id) { index, type in
                Button {
                    choose(type)
                } label: {
                    HStack(spacing: Theme.pagePadding) {
                        Text(type.resource).font(Theme.data)
                        if let short = type.shortNames.first {
                            Text(short).font(Theme.keycap).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(type.group.isEmpty ? "core" : type.group).font(.caption).foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(index == highlighted ? AnyShapeStyle(.selection) : AnyShapeStyle(.clear), in: RoundedRectangle(cornerRadius: 6))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(6)
    }
}
