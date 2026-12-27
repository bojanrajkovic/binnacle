import BinnacleUI
import KubeKit
import StateKit
import SwiftUI

/// The panel that `:` and ⌘K open over the table or the detail page. Return runs the command in
/// the field: a resource name, `helm`, `ns <name>`, `ctx <name>`, `pf`, or `owner <Kind>/<name>`. As the
/// user types, matching resource types appear under the field. After `owner`, the selected row's
/// owners appear instead. On a row with several owners, ⇧J opens the palette on `owner `.
///
/// It's a panel, not a toolbar field, because on macOS SwiftUI's `@FocusState` can't focus a text
/// field inside a toolbar item. In a narrow window, the toolbar also moves its items into the
/// overflow menu, where a shortcut can't focus them.
struct CommandPalette: View {
    @Bindable var model: WindowModel

    @State private var highlighted = 0
    @FocusState private var focused: Bool

    private var text: String { model.commandText ?? "" }
    private var completions: [Completion] { model.completions(for: text) }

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
                CompletionList(completions: completions, highlighted: highlighted) { completion in
                    Task { await model.submitCommand(completion.line(replacing: text)) }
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
        let line = model.commandLine(for: text, highlighted: highlighted)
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

/// A list of the resource types or owners that match the palette's text.
struct CompletionList: View {
    let completions: [Completion]
    let highlighted: Int
    let choose: (Completion) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(completions.enumerated()), id: \.element.id) { index, completion in
                Button {
                    choose(completion)
                } label: {
                    HStack(spacing: Theme.pagePadding) {
                        switch completion {
                        case .type(let type):
                            Text(type.resource).font(Theme.data)
                            if let short = type.shortNames.first {
                                Text(short).font(Theme.keycap).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text(type.group.isEmpty ? "core" : type.group).font(.caption).foregroundStyle(.secondary)
                        case .releases(let word):
                            Text(word).font(Theme.data)
                            Spacer()
                            Text(ResourceType.managedRelease.title).font(.caption).foregroundStyle(.secondary)
                        case .owner(let owner):
                            Text(owner.kind).font(Theme.data).foregroundStyle(.secondary)
                            Text(owner.name).font(Theme.data)
                            Spacer()
                            if owner.controller {
                                Text("controller").font(.caption).foregroundStyle(.secondary)
                            }
                        case .namespace(let choice):
                            Text(choice.title).font(Theme.data)
                            Spacer()
                            Text("namespace").font(.caption).foregroundStyle(.secondary)
                        case .context(let name):
                            Text(name).font(Theme.data)
                            Spacer()
                            Text("context").font(.caption).foregroundStyle(.secondary)
                        }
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
