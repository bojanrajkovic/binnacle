import StateKit
import SwiftUI

/// Preferences: which contexts are read-only.
struct SettingsView: View {
    let app: AppModel

    var body: some View {
        Form {
            Section {
                if app.contexts.isEmpty {
                    Text(app.kubeconfigProblem ?? "The kubeconfig defines no contexts.").foregroundStyle(.secondary)
                }
                ForEach(app.contexts) { context in
                    Toggle(isOn: Binding(
                        get: { app.settings.isReadOnly(context.name) },
                        set: { app.settings.setReadOnly($0, context: context.name) })
                    ) {
                        Text(context.name)
                        Text("Cluster \(context.cluster)").foregroundStyle(.secondary)
                    }
                }
            } header: {
                Text("Read-only contexts")
            } footer: {
                Text("In a read-only context, Binnacle won't open a shell or delete, restart, or scale anything. Turning read-only on closes any shell that's waiting at its prompt. The cluster's own permissions still apply everywhere.")
            }
        }
        .formStyle(.grouped)
        .frame(width: 480)
        .fixedSize(horizontal: false, vertical: true)
    }
}
