import BinnacleUI
import KubeKit
import StateKit
import SwiftUI

/// The panel that `:` and ⌘K open over the table or the detail page. Typing a resource name,
/// `ctx`, `ns`, or `pf` and pressing Return goes there. Matching resource types appear under the
/// field while typing.
///
/// It's a panel instead of a toolbar field because SwiftUI's `@FocusState` doesn't reach a text
/// field inside a toolbar item on macOS, so a shortcut couldn't focus it. A narrow window also
/// moved a toolbar field into the overflow menu, out of reach of the keys.
struct CommandPalette: View {
    @Bindable var model: WindowModel

    @State private var highlighted = 0
    @FocusState private var focused: Bool

    private var text: String { model.commandText ?? "" }
    private var completions: [ResourceType] { model.completions(for: text) }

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
        // Clicking anywhere else, or another shortcut that moves focus, closes the palette.
        .onChange(of: focused) { _, isFocused in
            if !isFocused, model.commandText != nil { model.closeCommandPalette() }
        }
        .onAppear { focused = true }
    }

    /// The field writes its text once more as it closes, so the binding ignores writes after the
    /// palette has closed. Otherwise that write would open the palette again.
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
        // With completions showing, Return takes the highlighted one and keeps any namespace typed after it.
        if let type = completions[safe: highlighted], ResourceType.named(text.split(separator: " ").first.map(String.init) ?? "", in: model.types) == nil {
            let rest = text.split(separator: " ").dropFirst().joined(separator: " ")
            line = [type.id, rest].filter { !$0.isEmpty }.joined(separator: " ")
        }
        model.closeCommandPalette()
        Task { await model.run(command: line) }
    }
}

extension View {
    /// Shows the command palette over the view while it's open. The table and the detail page
    /// each need it, because an overlay on the `NavigationStack` draws under a pushed page.
    func commandPalette(_ model: WindowModel) -> some View {
        overlay(alignment: .top) {
            if model.commandText != nil { CommandPalette(model: model) }
        }
    }
}

/// The toolbar button that opens the command palette. A narrow window moves it into the
/// toolbar's overflow menu, where it still works.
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

/// The resource types that match what has been typed.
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
