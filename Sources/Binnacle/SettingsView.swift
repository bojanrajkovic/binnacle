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
                    .accessibilityHint("Turns read-only on or off for this context.")
                }
            } header: {
                HStack {
                    Text("Context")
                    Spacer()
                    Text("Read-only")
                }
                // VoiceOver skips these headings because each switch's hint says what the switch does.
                .accessibilityHidden(true)
            } footer: {
                Text("In a read-only context, Binnacle won't open a shell or delete, restart, or scale anything. Turning read-only on closes any shell that's waiting at its prompt. The cluster's own permissions still apply everywhere.")
            }
            Section {
                Toggle("Sync contexts to iPhone and iPad", isOn: Binding(
                    get: { app.settings.syncsContexts },
                    set: { app.setSyncsContexts($0) }))
                if let problem = app.syncProblem {
                    Text(problem).foregroundStyle(.red)
                }
            } footer: {
                Text("Binnacle copies your contexts to your iCloud Keychain, along with their certificates, tokens, and client secrets. Contexts that use a token file don't sync. Contexts that use a credential plugin sync only if they sign in through kubelogin, with either the browser or client credentials. Turn off syncing to remove this Mac's contexts from iCloud Keychain.")
            }
        }
        .formStyle(.grouped)
        .frame(width: 480)
        .fixedSize(horizontal: false, vertical: true)
    }
}
