@preconcurrency import AppAuthCore
import Foundation
import Synchronization

/// Requests tokens from a context's OIDC provider.
struct OIDCProvider: Sendable {
    let settings: OIDCSettings

    /// Signs in as the client itself, with the client credentials grant. The provider doesn't
    /// issue a refresh token for this grant, so ``Credentials`` calls this method again when the
    /// token expires.
    func signInAsClient() async throws -> Credential {
        let request = OIDTokenRequest(
            configuration: try await configuration(), grantType: "client_credentials", authorizationCode: nil, redirectURL: nil,
            clientID: settings.clientID, clientSecret: settings.clientSecret, scopes: settings.scopes, refreshToken: nil,
            codeVerifier: nil, additionalParameters: settings.parameters, additionalHeaders: settings.headers)
        return try await send(request)
    }

    /// Reads the provider's endpoints from its discovery document.
    private func configuration() async throws -> OIDServiceConfiguration {
        let trust = ServerTrust(anchors: settings.certificateAuthorities, skipsVerification: settings.skipsVerification)
        ProviderSession.shared.use(trust, for: settings.issuer)
        let configuration: OIDServiceConfiguration
        do {
            configuration = try await OIDAuthorizationService.discoverConfiguration(forIssuer: settings.issuer)
        } catch {
            throw OIDCError(error, issuer: settings.issuer)
        }
        // AppAuth compares a token's issuer only with the discovery document's issuer, so this check
        // rejects a document from another issuer.
        guard configuration.issuer == settings.issuer else {
            throw OIDCError.wrongIssuer(expected: settings.issuer, found: configuration.issuer)
        }
        // Some providers, such as Google, issue tokens from another host, so the token endpoint needs the
        // same trust settings.
        ProviderSession.shared.use(trust, for: configuration.tokenEndpoint)
        return configuration
    }

    private func send(_ request: OIDTokenRequest) async throws -> Credential {
        try await withCheckedThrowingContinuation { continuation in
            OIDAuthorizationService.perform(request) { [settings] response, error in
                continuation.resume(with: Result {
                    guard let response else { throw OIDCError(error ?? URLError(.badServerResponse), issuer: settings.issuer) }
                    return try Self.credential(from: response, usesAccessToken: settings.usesAccessToken)
                })
            }
        }
    }

    /// Picks the token that the API server expects.
    static func credential(from response: OIDTokenResponse, usesAccessToken: Bool) throws -> Credential {
        if usesAccessToken {
            guard let token = response.accessToken else { throw OIDCError.missingToken("access token") }
            return Credential(secret: .token(token), expiry: response.accessTokenExpirationDate)
        }
        guard let token = response.idToken, let claims = OIDIDToken(idTokenString: token) else { throw OIDCError.missingToken("ID token") }
        return Credential(secret: .token(token), expiry: claims.expiresAt)
    }
}

extension Credentials {
    init(provider: OIDCProvider) {
        self.init { try await provider.signInAsClient() }
    }
}

/// The delegate for the URLSession that AppAuth uses. AppAuth has one session for the whole app, so
/// the delegate uses the server's address to look up the ``ServerTrust`` for each provider.
private final class ProviderSession: NSObject, URLSessionDelegate {
    static let shared = ProviderSession()

    private let trusts = Mutex<[String: ServerTrust]>([:])

    private override init() {
        super.init()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 30
        OIDURLSessionProvider.setSession(URLSession(configuration: configuration, delegate: self, delegateQueue: nil))
    }

    func use(_ trust: ServerTrust, for url: URL) {
        trusts.withLock { $0[Self.address(url.host() ?? "", url.port ?? 443)] = trust }
    }

    func urlSession(
        _ session: URLSession, didReceive challenge: URLAuthenticationChallenge
    ) async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        let space = challenge.protectionSpace
        guard space.authenticationMethod == NSURLAuthenticationMethodServerTrust,
            let trust = trusts.withLock({ $0[Self.address(space.host, space.port)] })
        else { return (.performDefaultHandling, nil) }
        return trust.answer(challenge)
    }

    private static func address(_ host: String, _ port: Int) -> String { "\(host.lowercased()):\(port)" }
}

public enum OIDCError: Error, LocalizedError, Equatable {
    /// The provider returned an OAuth error, such as `invalid_client`.
    case refused(host: String, reason: String)
    case failed(host: String, reason: String)
    case wrongIssuer(expected: URL, found: URL?)
    case missingToken(String)

    init(_ error: Error, issuer: URL) {
        let host = issuer.host() ?? issuer.absoluteString
        let error = error as NSError
        if error.domain == OIDOAuthTokenErrorDomain {
            self = .refused(host: host, reason: error.localizedDescription)
        } else {
            // For a network error, AppAuth's description includes the full URL, so this uses the system's
            // description. For an HTTP error, the underlying error contains the whole response body, so
            // this uses AppAuth's description.
            let cause = error.userInfo[NSUnderlyingErrorKey] as? URLError
            self = .failed(host: host, reason: cause?.localizedDescription ?? error.localizedDescription)
        }
    }

    public var errorDescription: String? {
        switch self {
        case .refused(let host, let reason): "The sign-in provider \(host) rejected the request: \(reason)"
        case .failed(let host, let reason): "Can't sign in with \(host): \(reason)"
        case .wrongIssuer(let expected, let found):
            "The sign-in provider's issuer should be \(expected.absoluteString), but the provider returned \(found?.absoluteString ?? "an empty issuer")."
        case .missingToken(let name): "The sign-in provider didn't return an \(name)."
        }
    }
}
