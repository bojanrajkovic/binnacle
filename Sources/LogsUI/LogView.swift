import AppKit
import BinnacleUI
import KubeKit
import StateKit
import SwiftUI
import UniformTypeIdentifiers

/// The Logs tab: a container's output, following new lines as they arrive.
public struct LogView: View {
    @Bindable var model: LogsModel

    public init(model: LogsModel) {
        self.model = model
    }

    public var body: some View {
        VStack(spacing: 0) {
            controls
            Divider()
            if let problem = model.problem, model.lines.isEmpty {
                ContentUnavailableView("No logs", systemImage: "text.alignleft", description: Text(problem))
            } else {
                lines
            }
        }
    }

    private var controls: some View {
        VStack(spacing: Theme.rowSpacing) {
            HStack(spacing: Theme.rowSpacing) {
                if model.pods.count > 1 {
                    Picker("Pod", selection: $model.pod) {
                        Text("All \(model.pods.count) pods").tag(PodInfo.ID?.none)
                        ForEach(model.pods) { pod in Text(pod.name).tag(PodInfo.ID?.some(pod.id)) }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 180)
                }
                if model.containers.count > 1 {
                    Picker("Container", selection: $model.container) {
                        Text(model.containers.first ?? "").tag(String?.none)
                        ForEach(model.containers.dropFirst(), id: \.self) { name in Text(name).tag(String?.some(name)) }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 120)
                }
                Spacer()
                Toggle("Previous", isOn: $model.previous)
                    .help("Read the container's run before its last restart")
                Toggle("Follow", isOn: $model.follow).disabled(model.previous)
            }
            .toggleStyle(.button)
            .controlSize(.small)

            HStack(spacing: Theme.rowSpacing) {
                TextField("Filter lines (regular expression)", text: $model.filter)
                    .textFieldStyle(.roundedBorder)
                    .controlSize(.small)
                Toggle("Wrap", isOn: $model.wrap)
                Toggle("Timestamps", isOn: $model.showTimestamps)
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(model.text(), forType: .string)
                } label: {
                    Image(systemName: "doc.on.doc").accessibilityLabel("Copy")
                }
                .help("Copy the lines shown")
                Button { save() } label: {
                    Image(systemName: "square.and.arrow.down").accessibilityLabel("Save")
                }
                .help("Save the lines shown to a file")
            }
            .toggleStyle(.button)
            .controlSize(.small)
        }
        .padding(Theme.pagePadding)
    }

    private var lines: some View {
        let lines = model.lines
        return ScrollViewReader { proxy in
            ScrollView(model.wrap ? .vertical : [.vertical, .horizontal]) {
                LazyVStack(alignment: .leading, spacing: 1) {
                    if model.buffer.dropped > 0 {
                        Text("\(model.buffer.dropped) earlier lines dropped")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    ForEach(lines) { line in
                        row(line).id(line.id)
                    }
                }
                .padding(Theme.pagePadding)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .onChange(of: lines.last?.id) { _, last in
                if model.follow, let last { proxy.scrollTo(last, anchor: .bottom) }
            }
        }
    }

    private func row(_ line: LogLine) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Theme.rowSpacing) {
            if model.showsPodNames {
                Text(line.pod).foregroundStyle(.tint).lineLimit(1)
            }
            if model.showTimestamps {
                Text(line.clock).foregroundStyle(.secondary)
            }
            Text(line.text)
                .foregroundStyle(line.level.color)
                .lineLimit(model.wrap ? nil : 1)
                .fixedSize(horizontal: !model.wrap, vertical: true)
        }
        .font(Theme.code)
        .textSelection(.enabled)
    }

    private func save() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.plainText]
        panel.nameFieldStringValue = "\(model.pods.first?.name ?? "logs").log"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try model.text().write(to: url, atomically: true, encoding: .utf8)
        } catch {
            NSAlert(error: error).runModal()
        }
    }
}
