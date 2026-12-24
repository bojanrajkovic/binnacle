#if os(iOS)
import AuthenticationServices
import StateKit
import SwiftUI

/// Asks the user to sign in to the context's OIDC provider, and opens the provider's page.
public struct SignInView: View {
    let model: WindowModel
    /// Why the user has to sign in, or why the last try failed.
    let reason: String

    @Environment(\.webAuthenticationSession) private var webAuthenticationSession
    @State private var isSigningIn = false

    public init(model: WindowModel, reason: String) {
        self.model = model
        self.reason = reason
    }

    public var body: some View {
        ContentUnavailableView {
            Label("Sign in to \(model.context?.name ?? "the cluster")", systemImage: "person.badge.key")
        } description: {
            Text(reason)
        } actions: {
            Button("Sign In…") {
                isSigningIn = true
                Task {
                    await model.signIn(openPage: open)
                    isSigningIn = false
                }
            }
            .buttonStyle(.borderedProminent)
            .disabled(isSigningIn)
        }
    }

    private func open(_ page: URL, scheme: String) async throws -> URL {
        do {
            return try await webAuthenticationSession.authenticate(using: page, callback: .customScheme(scheme), additionalHeaderFields: [:])
        } catch ASWebAuthenticationSessionError.canceledLogin {
            throw CancellationError()
        }
    }
}
#endif
