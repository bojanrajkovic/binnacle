import BinnacleUI
import KubeKit
import StateKit
import SwiftUI

/// The `:` field in the toolbar. Typing a resource name, `ctx`, `ns`, or `pf` and pressing Return
/// goes there. Matching resource types appear under the field while typing.
struct CommandField: View {
    @Bindable var model: WindowModel
    /// Starts the field with text and its completions showing, for screenshots.
    var initialText = ""

    @State private var text = ""
    @State private var highlighted = 0
    @FocusState private var focused: Bool

    private var completions: [ResourceType] { model.completions(for: text) }

    var body: some View {
        HStack(spacing: 4) {
            Text(":").font(Theme.data).foregroundStyle(.tint)
            TextField("pods, deploy kube-system, ctx, ns", text: $text)
                .textFieldStyle(.plain)
                .font(Theme.data)
                .focused($focused)
                .onSubmit(submit)
                .onKeyPress(.downArrow) { move(1) }
                .onKeyPress(.upArrow) { move(-1) }
                .onKeyPress(.escape) {
                    text = ""
                    model.focusRequest = .table
                    return .handled
                }
            Text("⌘K").font(Theme.keycap).foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 8)
        .frame(minWidth: 220, idealWidth: 320, maxWidth: 420)
        .popover(isPresented: .constant(focused && !completions.isEmpty), attachmentAnchor: .rect(.bounds), arrowEdge: .bottom) {
            CompletionList(types: completions, highlighted: highlighted) { type in
                text = type.resource
                submit()
            }
        }
        .onChange(of: text) { _, _ in highlighted = 0 }
        .onChange(of: model.focusRequest) { _, request in
            if request == .command {
                focused = true
                model.focusRequest = nil
            }
        }
        .onAppear {
            if !initialText.isEmpty {
                text = initialText
                focused = true
            }
        }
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
        text = ""
        model.focusRequest = .table
        Task { await model.run(command: line) }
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
        .frame(width: 360)
    }
}
