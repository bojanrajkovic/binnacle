@preconcurrency import AppAuthCore
import Foundation
import Synchronization

/// Requests tokens from a context's OIDC provider.
struct OIDCProvider: Sendable {
    let settings: OIDCSettings

    /// Signs in as the client itself, with the client credentials grant. The provider doesn't
    /// issue a refresh token for this grant, so ``Credentials`` calls this method again when the
    /// token expires.
    func signInAsClient() async throws -> SignIn {
        let request = OIDTokenRequest(
            configuration: try await configuration(), grantType: "client_credentials", authorizationCode: nil, redirectURL: nil,
            clientID: settings.clientID, clientSecret: settings.clientSecret, scopes: settings.scopes, refreshToken: nil,
            codeVerifier: nil, additionalParameters: settings.parameters, additionalHeaders: settings.headers)
        return try await send(request)
    }

    /// Requests new tokens. If the provider doesn't return a new refresh token, the result contains the
    /// old one, which is still valid.
    func refresh(_ refreshToken: String) async throws -> SignIn {
        let request = OIDTokenRequest(
            configuration: try await configuration(), grantType: OIDGrantTypeRefreshToken, authorizationCode: nil, redirectURL: nil,
            clientID: settings.clientID, clientSecret: settings.clientSecret, scopes: nil, refreshToken: refreshToken,
            codeVerifier: nil, additionalParameters: nil, additionalHeaders: settings.headers)
        var signIn = try await send(request)
        signIn.refreshToken = signIn.refreshToken ?? refreshToken
        return signIn
    }

    /// Signs the user in on the provider's page. If `addsOfflineAccess` is true, this requests the
    /// `offline_access` scope when the provider supports it. Many providers return a refresh token only
    /// for that scope.
    func signInWithBrowser(
        addsOfflineAccess: Bool, openPage: @MainActor (_ page: URL, _ scheme: String) async throws -> URL
    ) async throws -> SignIn {
        guard case .browser(let redirects, let usesPKCE) = settings.grant else { throw ImportProblem.invalidSettings }
        let configuration = try await configuration()
        let supportsOffline = configuration.discoveryDocument?.scopesSupported?.contains("offline_access") == true
        let scopes = settings.scopes + (addsOfflineAccess && supportsOffline && !settings.scopes.contains("offline_access") ? ["offline_access"] : [])

        let listener = try await RedirectListener(redirects: redirects)
        defer { listener.stop() }
        let verifier = usesPKCE ? OIDAuthorizationRequest.generateCodeVerifier() : nil
        let request = OIDAuthorizationRequest(
            configuration: configuration, clientId: settings.clientID, clientSecret: settings.clientSecret,
            scope: scopes.joined(separator: " "), redirectURL: listener.redirect, responseType: OIDResponseTypeCode,
            state: OIDAuthorizationRequest.generateState(), nonce: OIDAuthorizationRequest.generateState(), codeVerifier: verifier,
            codeChallenge: verifier.flatMap(OIDAuthorizationRequest.codeChallengeS256(forVerifier:)),
            codeChallengeMethod: usesPKCE ? OIDOAuthorizationRequestCodeChallengeMethodS256 : nil, additionalParameters: settings.parameters)
        let answer = try await openPage(request.authorizationRequestURL(), RedirectListener.scheme)

        let response = OIDAuthorizationResponse(request: request, parameters: try Self.parameters(of: answer, state: request.state, issuer: settings.issuer))
        guard let exchange = response.tokenExchangeRequest(withAdditionalParameters: nil, additionalHeaders: settings.headers) else {
            throw OIDCError.missingToken("authorization code")
        }
        return try await send(exchange, after: response)
    }

    /// Returns the query parameters of the URL that the provider redirected to. Throws `wrongState`
    /// when the URL's `state` differs from the request's, because the URL then belongs to a different
    /// sign-in.
    static func parameters(of answer: URL, state: String?, issuer: URL) throws -> [String: NSString] {
        let items = URLComponents(url: answer, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let values = Dictionary(items.compactMap { item in item.value.map { (item.name, $0) } }, uniquingKeysWith: { first, _ in first })
        guard let state, values["state"] == state else { throw OIDCError.wrongState }
        if let code = values["error"] {
            throw OIDCError.refused(host: issuer.host() ?? "", code: code, reason: values["error_description"]?.replacingOccurrences(of: "+", with: " ") ?? code)
        }
        return values.mapValues { $0 as NSString }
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

    /// Sends a token request. `authorization` is the response from the sign-in page. When it's set,
    /// AppAuth checks that the ID token contains the nonce from the sign-in request.
    private func send(_ request: OIDTokenRequest, after authorization: OIDAuthorizationResponse? = nil) async throws -> SignIn {
        try await withCheckedThrowingContinuation { continuation in
            OIDAuthorizationService.perform(request, originalAuthorizationResponse: authorization) { [settings] response, error in
                continuation.resume(with: Result {
                    guard let response else { throw OIDCError(error ?? URLError(.badServerResponse), issuer: settings.issuer) }
                    return try Self.signIn(from: response, usesAccessToken: settings.usesAccessToken)
                })
            }
        }
    }

    /// Picks the token that the API server expects.
    static func signIn(from response: OIDTokenResponse, usesAccessToken: Bool) throws -> SignIn {
        if usesAccessToken {
            guard let token = response.accessToken else { throw OIDCError.missingToken("access token") }
            return SignIn(token: token, expiry: response.accessTokenExpirationDate, refreshToken: response.refreshToken)
        }
        guard let token = response.idToken, let claims = OIDIDToken(idTokenString: token) else { throw OIDCError.missingToken("ID token") }
        return SignIn(token: token, expiry: claims.expiresAt, refreshToken: response.refreshToken)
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
    case refused(host: String, code: String, reason: String)
    case failed(host: String, reason: String)
    case wrongIssuer(expected: URL, found: URL?)
    case missingToken(String)
    /// The `state` in the provider's redirect doesn't match the one in the request.
    case wrongState
    case noFreePort

    init(_ error: Error, issuer: URL) {
        let host = issuer.host() ?? issuer.absoluteString
        let error = error as NSError
        if error.domain == OIDOAuthTokenErrorDomain {
            let answer = error.userInfo[OIDOAuthErrorResponseErrorKey] as? [String: Any]
            self = .refused(host: host, code: answer?[OIDOAuthErrorFieldError] as? String ?? "", reason: error.localizedDescription)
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
        case .refused(let host, _, let reason): "The sign-in provider \(host) rejected the request: \(reason)"
        case .failed(let host, let reason): "Can't sign in with \(host): \(reason)"
        case .wrongIssuer(let expected, let found):
            "The sign-in provider's issuer should be \(expected.absoluteString), but the provider returned \(found?.absoluteString ?? "an empty issuer")."
        case .missingToken(let name): "The sign-in provider didn't return an \(name)."
        case .wrongState: "The response from the sign-in page doesn't match the request. Try again."
        case .noFreePort: "Another app is using the port that the sign-in page redirects to."
        }
    }
}
