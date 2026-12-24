import Foundation

/// The tokens from a sign-in through the provider's page.
struct SignIn: Codable, Equatable {
    /// The token for the API server.
    var token: String
    var expiry: Date?
    /// The token that Binnacle uses to request new tokens without the sign-in page. Nil when the
    /// provider didn't return a refresh token.
    var refreshToken: String?

    var credential: Credential { Credential(secret: .token(token), expiry: expiry) }

    enum NextStep: Equatable {
        case use(Credential)
        case refresh(String)
        case signIn(SignInRequired)
    }

    /// Decides whether to use the saved token, refresh it, or ask the user to sign in. `rejected` is
    /// the last credential that the API server rejected. The server can reject a token before it
    /// expires.
    static func nextStep(saved: SignIn?, rejected: Credential.Secret?, now: Date) -> NextStep {
        guard let saved else { return .signIn(.notSignedIn) }
        if saved.credential.secret != rejected, !saved.credential.needsRefresh(now: now) { return .use(saved.credential) }
        if let refreshToken = saved.refreshToken { return .refresh(refreshToken) }
        return .signIn(saved.credential.secret == rejected ? .rejected : .expired)
    }
}

/// The user has to sign in through the provider's page before Binnacle can connect.
public enum SignInRequired: Error, LocalizedError, Equatable {
    case notSignedIn
    /// The token expired, and Binnacle couldn't refresh it.
    case expired
    /// The API server rejected the token from the last sign-in.
    case rejected

    public var errorDescription: String? {
        switch self {
        case .notSignedIn: "You need to sign in to use this cluster."
        case .expired: "Your sign-in has expired."
        case .rejected: "The cluster rejected your last sign-in."
        }
    }
}

/// Stores the tokens from sign-ins on this device. Contexts with the same provider, client, and
/// scopes share one sign-in.
public struct SignInStore: Sendable {
    let read: @Sendable (_ name: String) throws -> Data?
    let write: @Sendable (_ document: Data, _ name: String) throws -> Void
    let remove: @Sendable (_ name: String) throws -> Void
    let names: @Sendable () throws -> [String]

    /// Stores the tokens in this device's Keychain, without syncing them. Providers such as Dex replace
    /// a refresh token each time it's used, so two devices with the same refresh token would sign each
    /// other out.
    public static let keychain: SignInStore = {
        let items = KeychainItems(service: "com.coderinserepeat.binnacle.sign-ins", isSynced: false)
        return SignInStore(
            read: { name in try items.all().first { $0.name == name }?.document },
            write: { try items.save($0, name: $1) },
            remove: { try items.remove($0) },
            names: { try items.all().map(\.name) })
    }()

    func signIn(for settings: OIDCSettings) throws -> SignIn? {
        try read(settings.signInName).flatMap { try? JSONDecoder().decode(SignIn.self, from: $0) }
    }

    func save(_ signIn: SignIn, for settings: OIDCSettings) throws {
        try write(JSONEncoder().encode(signIn), settings.signInName)
    }

    /// Removes the sign-ins that no context in the kubeconfigs uses.
    public func removeUnused(by kubeconfigs: [Kubeconfig]) throws {
        let used = Set(kubeconfigs.flatMap { kubeconfig in
            kubeconfig.contexts.compactMap { try? kubeconfig.oidcSettings(context: $0.name)?.signInName }
        })
        for name in try names() where !used.contains(name) { try remove(name) }
    }
}

extension OIDCSettings {
    /// Identifies the sign-in. It includes every setting that changes which token the provider returns.
    var signInName: String {
        let extra = parameters.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }
        return ([issuer.absoluteString, clientID, usesAccessToken ? "access" : "id"] + scopes.sorted() + extra).joined(separator: " ")
    }
}

/// Runs one task at a time for each sign-in. Contexts can share a sign-in, and many providers accept a
/// refresh token only once.
actor SignInQueue {
    static let shared = SignInQueue()

    private var last: [String: Task<Void, Never>] = [:]

    func run<T: Sendable>(_ name: String, _ work: @escaping @Sendable () async throws -> T) async throws -> T {
        let task = Task { [previous = last[name]] in
            await previous?.value
            return try await work()
        }
        last[name] = Task { _ = try? await task.value }
        return try await task.value
    }
}

extension Credentials {
    /// Uses the saved sign-in, and refreshes it when its token expires. Throws ``SignInRequired`` when
    /// the user has to sign in again.
    init(provider: OIDCProvider, signIns: SignInStore) {
        if case .clientCredentials = provider.settings.grant {
            self.init { _ in try await provider.signInAsClient().credential }
            return
        }
        self.init { rejected in
            try await SignInQueue.shared.run(provider.settings.signInName) {
                let saved = try signIns.signIn(for: provider.settings)
                switch SignIn.nextStep(saved: saved, rejected: rejected, now: .now) {
                case .use(let credential):
                    return credential
                case .signIn(let reason):
                    throw reason
                case .refresh(let token):
                    do {
                        let fresh = try await provider.refresh(token)
                        try signIns.save(fresh, for: provider.settings)
                        return fresh.credential
                    } catch OIDCError.refused, OIDCError.missingToken {
                        // The provider rejected the refresh token, or its response didn't include a
                        // token for the API server.
                        var expired = saved
                        expired?.refreshToken = nil
                        if let expired { try signIns.save(expired, for: provider.settings) }
                        throw SignInRequired.expired
                    }
                }
            }
        }
    }
}

extension Kubeconfig {
    /// Signs in to the context's provider and saves the tokens. `openPage` shows the provider's page
    /// until it redirects to a URL with the given scheme, and returns that URL.
    public func signIn(
        context: String, signIns: SignInStore, openPage: @MainActor (_ page: URL, _ scheme: String) async throws -> URL
    ) async throws {
        guard let settings = try oidcSettings(context: context) else { throw KubeconfigError.unusableContext(context) }
        let provider = OIDCProvider(settings: settings)
        let signIn: SignIn
        do {
            signIn = try await provider.signInWithBrowser(addsOfflineAccess: true, openPage: openPage)
        } catch OIDCError.refused(_, "invalid_scope", _) {
            // The provider supports `offline_access`, but not for this client.
            signIn = try await provider.signInWithBrowser(addsOfflineAccess: false, openPage: openPage)
        }
        try signIns.save(signIn, for: settings)
    }

    func oidcSettings(context: String) throws -> OIDCSettings? {
        try plugin(context: context).flatMap { try OIDCSettings(arguments: $0.arguments) }
    }
}
