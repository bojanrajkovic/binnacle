#if os(iOS)
import KubeKit
import SwiftUI

/// Shows the contexts in a kubeconfig, and saves the ones the user leaves checked.
struct ImportView: View {
    let candidates: [ImportCandidate]
    /// The names of the contexts on this device. Importing one of them replaces it.
    let existing: Set<String>
    let save: ([StoredContext]) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var chosen: Set<String>
    @State private var confirmsReplacing = false

    init(candidates: [ImportCandidate], existing: Set<String>, save: @escaping ([StoredContext]) -> Void) {
        self.candidates = candidates
        self.existing = existing
        self.save = save
        _chosen = State(initialValue: Set(candidates.filter { $0.problem == nil }.map(\.id)))
    }

    var body: some View {
        NavigationStack {
            List {
                let supported = candidates.filter { $0.problem == nil }
                let unsupported = candidates.filter { $0.problem != nil }
                if !supported.isEmpty {
                    Section("Contexts") { ForEach(supported) { row($0) } }
                }
                if !unsupported.isEmpty {
                    Section("Not supported on this device") {
                        ForEach(unsupported) { candidate in
                            VStack(alignment: .leading) {
                                Text(candidate.context.name)
                                Text(candidate.problem?.localizedDescription ?? "").font(.subheadline)
                            }
                            .foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .navigationTitle("Import Contexts")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Import") {
                        if replaced.isEmpty { finish() } else { confirmsReplacing = true }
                    }
                    .disabled(chosen.isEmpty)
                }
            }
            .alert("Replace \(replaced.formatted())?", isPresented: $confirmsReplacing) {
                Button("Replace", role: .destructive) { finish() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("This device already has \(replaced.count == 1 ? "a context with this name" : "contexts with these names"). Importing replaces the saved credentials.")
            }
        }
    }

    private var replaced: [String] {
        candidates.map(\.id).filter { chosen.contains($0) && existing.contains($0) }
    }

    private func row(_ candidate: ImportCandidate) -> some View {
        let context = candidate.context
        return Toggle(isOn: Binding(
            get: { chosen.contains(candidate.id) },
            set: { if $0 { chosen.insert(candidate.id) } else { chosen.remove(candidate.id) } })
        ) {
            Text(context.name)
            Text("\(context.user) on \(context.cluster)").foregroundStyle(.secondary)
            if existing.contains(context.name) { Text("Replaces the context on this device").foregroundStyle(.orange) }
        }
    }

    private func finish() {
        save(candidates.filter { chosen.contains($0.id) }.compactMap(\.stored))
        dismiss()
    }
}
#endif
