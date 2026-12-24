#if os(iOS)
import KubeKit
import OSLog
import StateKit
import SwiftUI
import UniformTypeIdentifiers

/// Lists the contexts on this device. The user can mark one read-only, remove it, or import more from
/// a kubeconfig.
public struct ContextsView: View {
    let app: AppModel
    /// Where to save contexts. Nil while the app shows the demo data, which can't change.
    let store: ContextStore?
    /// A kubeconfig that another app opened in Binnacle. The view reads it and sets this to nil.
    @Binding var openedFile: URL?
    /// Runs with the names of the contexts that were added, replaced, or removed.
    let changed: (Set<String>) async -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var choosesFile = false
    @State private var opened: OpenedKubeconfig?
    @State private var removing: ContextInfo?
    @State private var problem: String?

    public init(app: AppModel, store: ContextStore?, openedFile: Binding<URL?>, changed: @escaping (Set<String>) async -> Void) {
        self.app = app
        self.store = store
        _openedFile = openedFile
        self.changed = changed
    }

    public var body: some View {
        NavigationStack {
            List {
                if !app.contexts.isEmpty {
                    Section {
                        ForEach(app.contexts) { row($0) }
                    } header: {
                        HStack {
                            Text("Context")
                            Spacer()
                            Text("Read-only")
                        }
                        // VoiceOver skips these headings because each switch's hint says what the switch does.
                        .accessibilityHidden(true)
                    } footer: {
                        Text("In a read-only context, Binnacle won't open a shell or delete, restart, or scale anything. The cluster's own permissions still apply everywhere.")
                    }
                }
                if store != nil {
                    Section {
                        Button("Import Kubeconfig…", systemImage: "square.and.arrow.down") { choosesFile = true }
                    } footer: {
                        Text("Binnacle keeps the credentials in this device's Keychain. To sync contexts from a Mac instead, turn on sync in Binnacle's Settings on the Mac.")
                    }
                }
            }
            .navigationTitle("Contexts")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        // A kubeconfig often has no file extension, so the picker can't filter by type.
        .fileImporter(isPresented: $choosesFile, allowedContentTypes: [.item]) { result in
            switch result {
            case .success(let url): open(url)
            case .failure(let error): problem = error.localizedDescription
            }
        }
        .onChange(of: openedFile, initial: true) { _, url in
            guard let url else { return }
            openedFile = nil
            open(url)
        }
        .sheet(item: $opened) { kubeconfig in
            ImportView(candidates: kubeconfig.candidates, existing: Set(app.contexts.map(\.name).filter { !app.isSynced($0) })) { save($0) }
        }
        .alert("Remove \(removing?.name ?? "")?", isPresented: isPresented($removing), presenting: removing) { context in
            Button("Remove", role: .destructive) { remove(context) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("This deletes its credentials from this device. The cluster doesn't change.")
        }
        .alert("Can't import contexts", isPresented: isPresented($problem), presenting: problem) { _ in
            Button("OK") {}
        } message: { problem in
            Text(problem)
        }
    }

    private func row(_ context: ContextInfo) -> some View {
        let isSynced = app.isSynced(context.name)
        return Toggle(isOn: Binding(
            get: { app.settings.isReadOnly(context.name) },
            set: { app.settings.setReadOnly($0, context: context.name) })
        ) {
            Text(context.name)
            Text("\(context.user) on \(context.cluster)").foregroundStyle(.secondary)
            if isSynced { Text("Synced from your Mac").foregroundStyle(.secondary) }
        }
        .accessibilityHint("Turns read-only on or off for this context.")
        .disabled(app.settings.readOnlyOnMac.contains(context.name))
        .swipeActions {
            if store != nil, !isSynced {
                Button("Remove", systemImage: "trash") { removing = context }.tint(.red)
            }
        }
    }

    private func isPresented<Value>(_ value: Binding<Value?>) -> Binding<Bool> {
        Binding(get: { value.wrappedValue != nil }, set: { if !$0 { value.wrappedValue = nil } })
    }

    private func open(_ url: URL) {
        do {
            opened = try OpenedKubeconfig(contentsOf: url)
        } catch {
            problem = error.localizedDescription
        }
    }

    private func save(_ contexts: [StoredContext]) {
        guard let store else { return }
        var saved = Set<String>()
        do {
            for context in contexts {
                try store.save(context)
                saved.insert(context.name)
            }
        } catch {
            problem = error.localizedDescription
        }
        Task { await changed(saved) }
    }

    private func remove(_ context: ContextInfo) {
        do {
            try store?.remove(context.name)
            Task { await changed([context.name]) }
        } catch {
            problem = error.localizedDescription
        }
    }
}

/// A kubeconfig file that the user chose, split into its contexts.
private struct OpenedKubeconfig: Identifiable {
    let id = UUID()
    let candidates: [ImportCandidate]

    init(contentsOf url: URL) throws {
        // A file outside the app's container can be read only between these two calls.
        let isScoped = url.startAccessingSecurityScopedResource()
        defer {
            if isScoped { url.stopAccessingSecurityScopedResource() }
            Self.deleteInboxCopy(url)
        }
        candidates = try Kubeconfig(documents: [String(contentsOf: url, encoding: .utf8)]).importCandidates()
        if candidates.isEmpty { throw CocoaError(.fileReadCorruptFile, userInfo: [NSLocalizedDescriptionKey: "The file defines no contexts."]) }
    }

    /// iOS copies a file from AirDrop into the app's `Documents/Inbox` folder and leaves it there. The
    /// copy contains credentials, so this deletes it. A file anywhere else belongs to the user.
    private static func deleteInboxCopy(_ url: URL) {
        let inbox = URL.documentsDirectory.appending(path: "Inbox").resolvingSymlinksInPath()
        guard url.resolvingSymlinksInPath().deletingLastPathComponent().path == inbox.path else { return }
        do {
            try FileManager.default.removeItem(at: url)
        } catch {
            Logger(subsystem: "com.coderinserepeat.binnacle", category: "import")
                .error("couldn't delete the kubeconfig copy in Documents/Inbox: \(error.localizedDescription, privacy: .public)")
        }
    }
}
#endif
