import AppKit
import BinnacleUI
import KubeKit
import StateKit
import SwiftUI

/// Copies a file or folder between the Mac and a container. The list below the path field shows
/// the folder in the path, so the user can type a path or click through folders.
public struct TransferSheet: View {
    @State private var model: TransferModel
    @Environment(\.dismiss) private var dismiss
    @FocusState private var pathFocused: Bool

    public init(model: TransferModel) {
        _model = State(initialValue: model)
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: Theme.pagePadding) {
            Text("Transfer Files: \(model.target.name)")
                .font(.headline)
                .lineLimit(1)
                .truncationMode(.middle)
            Group {
                choices
                pathField
                listing
            }
            .disabled(model.isCopying)
            status
        }
        .padding(20)
        .frame(width: 500)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button(isFinished ? "Close" : "Cancel") { if model.isCopying { model.cancel() } else { dismiss() } }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button(model.direction == .download ? "Download…" : "Upload", action: start).disabled(!model.canStart)
            }
        }
        .alert(
            "Replace \(replacing?.isFolder == true ? "files in " : "")\(replacing?.destination ?? "")?",
            isPresented: Binding(get: { replacing != nil }, set: { if !$0, replacing != nil { model.cancel() } }),
            presenting: replacing
        ) { upload in
            Button("Replace", role: .destructive) { model.replace(upload) }
            Button("Cancel", role: .cancel) {}
        } message: { upload in
            Text(explanation(of: upload))
        }
        .task {
            await model.load()
            pathFocused = true
        }
        .onDisappear { model.close() }
    }

    private var choices: some View {
        Grid(alignment: .leadingFirstTextBaseline, verticalSpacing: Theme.rowSpacing) {
            GridRow {
                Picker("Direction", selection: $model.direction) {
                    Text("Download").tag(TransferModel.Direction.download)
                    Text("Upload").tag(TransferModel.Direction.upload)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                Picker("Container", selection: $model.container) {
                    ForEach(model.containers, id: \.self) { Text($0).tag(String?.some($0)) }
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
            if model.direction == .upload {
                GridRow {
                    HStack {
                        Button("Choose…", action: chooseSource)
                        Text(model.source?.lastPathComponent ?? "No file or folder chosen")
                            .foregroundStyle(model.source == nil ? .secondary : .primary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .help(model.source?.path ?? "")
                    }
                    .gridCellColumns(2)
                }
            }
        }
    }

    private var pathField: some View {
        HStack {
            TextField("Path in the container", text: $model.path)
                .font(Theme.data)
                .textFieldStyle(.roundedBorder)
                .autocorrectionDisabled()
                .focused($pathFocused)
                .onKeyPress(.downArrow) { move(1) }
                .onKeyPress(.upArrow) { move(-1) }
                .onKeyPress(.tab) { model.completeHighlighted() ? .handled : .ignored }
            Button("Reload", systemImage: "arrow.clockwise") { model.reloadListing() }
                .labelStyle(.iconOnly)
                .help("List the folder again")
        }
    }

    private var listing: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(model.matches.enumerated()), id: \.element.id) { index, entry in
                        row(entry, highlighted: index == model.highlighted)
                    }
                }
                .padding(4)
            }
            .onChange(of: model.highlighted) { _, index in
                if let index, let entry = model.matches[safe: index] { proxy.scrollTo(entry.id) }
            }
        }
        .frame(height: 200)
        .overlay { listingNote }
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 6))
    }

    private func row(_ entry: FolderListing.Entry, highlighted: Bool) -> some View {
        Button {
            model.complete(entry)
            pathFocused = true
        } label: {
            Label {
                Text(entry.name).font(Theme.data).lineLimit(1).truncationMode(.middle)
            } icon: {
                Image(systemName: entry.isFolder ? "folder.fill" : "doc")
                    .foregroundStyle(entry.isFolder ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                    .frame(width: 18)
                    .accessibilityLabel(entry.isFolder ? "Folder" : "File")
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(highlighted ? AnyShapeStyle(.selection) : AnyShapeStyle(.clear), in: RoundedRectangle(cornerRadius: 4))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// What the list's area says when it has no rows.
    @ViewBuilder
    private var listingNote: some View {
        if let problem = model.problem {
            note(problem)
        } else {
            switch model.listing {
            case nil: ProgressView().controlSize(.small)
            case .failed(let reason): note("Can't list this folder. \(reason)")
            case .loaded(let entries) where entries.isEmpty: note("This folder is empty.")
            case .loaded where model.matches.isEmpty: note("Nothing here starts with “\(model.typed.name)”.")
            case .loaded: EmptyView()
            }
        }
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(.callout)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .textSelection(.enabled)
            .padding()
    }

    /// The line below the list: the progress, the result, or why uploads are refused.
    @ViewBuilder
    private var status: some View {
        switch model.phase {
        case .checking, .copying(nil):
            ProgressView().progressViewStyle(.linear)
        case .copying(let progress?):
            bar(progress)
        case .finished(let message, let caveat, let file):
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 4) {
                    Label(message, systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    if let caveat { caveatText(caveat) }
                }
                Spacer()
                if let file {
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([file]) }
                }
            }
        case .failed(let reason):
            Label(reason, systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.red)
                .lineLimit(6)
                .textSelection(.enabled)
                .help(reason)
        case .choosing, .confirmingReplace:
            if model.direction == .upload, let refusal = model.uploadRefusal {
                Text("\(refusal) You can still download.").font(.callout).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private func caveatText(_ caveat: DownloadCaveat) -> some View {
        switch caveat {
        case .changed: Text(caveat.message).font(.callout).foregroundStyle(.secondary)
        case .damaged: Text(caveat.message).font(.callout).foregroundStyle(.orange).lineLimit(6).help(caveat.message)
        }
    }

    private func bar(_ progress: TransferProgress) -> some View {
        let style = ByteCountFormatStyle(style: .binary, spellsOutZero: false)
        let done = Int64(progress.done).formatted(style)
        return VStack(alignment: .leading, spacing: 4) {
            if let total = progress.total {
                ProgressView(value: Double(progress.done), total: Double(max(total, 1)))
                Text("\(done) of \(Int64(total).formatted(style))")
            } else {
                ProgressView().progressViewStyle(.linear)
                Text("\(done) received")
            }
        }
        .font(.callout)
        .monospacedDigit()
        .foregroundStyle(.secondary)
    }

    private var isFinished: Bool { if case .finished = model.phase { true } else { false } }

    private var replacing: TransferModel.Upload? {
        if case .confirmingReplace(let upload) = model.phase { upload } else { nil }
    }

    private func explanation(of upload: TransferModel.Upload) -> String {
        let place = "\(model.target.name), namespace \(model.target.namespace ?? "default"), context \(model.context)"
        return upload.isFolder
            ? "In \(place), this replaces the files that have the same names and keeps the others. It can't be undone."
            : "This replaces the file in \(place). It can't be undone."
    }

    private func move(_ delta: Int) -> KeyPress.Result {
        model.moveHighlight(by: delta)
        return .handled
    }

    private func start() {
        guard model.direction == .download else { return model.upload() }
        let panel = NSSavePanel()
        // By default the panel shows `app.yaml` as `app`.
        panel.isExtensionHidden = false
        panel.nameFieldStringValue = model.downloadName
        guard panel.runModal() == .OK, let url = panel.url else { return }
        model.download(to: url)
    }

    private func chooseSource() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        model.source = url
    }
}
