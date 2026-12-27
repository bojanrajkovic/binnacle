import Foundation
import Security
import Synchronization
import Yams

/// The address of an API server, how to sign in to it, and which certificates to trust.
/// ``Kubeconfig/connection(context:credentials:)`` builds these from a context.
struct ConnectionSettings: Sendable {
    enum Authentication: Sendable {
        case basic(username: String, password: String)
        case token(String)
        /// The path of a file that contains a bearer token. `Transport` reads the file before each
        /// request, because another program can replace the token. If the file can't be read,
        /// `Transport` uses `fallback`, the kubeconfig's own token, as kubectl does.
        case tokenFile(String, fallback: String?)
        case certificate(Identity)
        /// Credentials that expire, from an exec plugin or an OIDC provider.
        case credentials(Credentials)
    }

    let server: URL
    let authentication: Authentication
    let trust: ServerTrust
}

/// Sends requests to an API server and opens its WebSocket streams.
///
/// `Transport` sends a bearer token, or a username and password, in the `Authorization` header. It
/// presents a client certificate in the TLS handshake. For a user with an exec plugin, `Transport`
/// asks ``Credentials`` for the current credential before each request, so the first request after
/// a refresh uses the new credential. When the plugin prints a new client certificate, `Transport`
/// also replaces its URLSession. A connection presents its client certificate only in the TLS
/// handshake, so later requests need new connections.
public final class Transport: NSObject, Sendable {
    public let baseURL: URL
    private let authentication: ConnectionSettings.Authentication
    private let identity: Mutex<CurrentIdentity>
    private let trust: ServerTrust
    // The session's delegate is `self`, so `init` makes the first session after `super.init`.
    private let sessions = Mutex<URLSession?>(nil)
    private var session: URLSession { sessions.withLock { $0! } }

    init(_ settings: ConnectionSettings) {
        baseURL = settings.server
        authentication = settings.authentication
        trust = settings.trust
        if case .certificate(let certificate) = settings.authentication {
            identity = Mutex(CurrentIdentity(identity: certificate, secret: nil))
        } else {
            identity = Mutex(CurrentIdentity(identity: nil, secret: nil))
        }
        super.init()
        sessions.withLock { $0 = makeSession() }
    }

    private func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 30
        configuration.httpMaximumConnectionsPerHost = 16
        return URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
    }

    /// Builds a request for an API path such as `/api/v1/pods`, with the credentials attached.
    public func request(path: String, query: [URLQueryItem] = [], accept: String = "application/json") async throws -> URLRequest {
        guard var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else {
            throw TransportError.badURL(path)
        }
        components.path = (components.path == "/" ? "" : components.path) + path
        components.percentEncodedQuery = query.isEmpty ? nil : Self.encodedQuery(query)
        guard let url = components.url else { throw TransportError.badURL(path) }

        var request = URLRequest(url: url)
        request.setValue(accept, forHTTPHeaderField: "Accept")
        if let header = try await authorizationHeader() {
            request.setValue(header, forHTTPHeaderField: "Authorization")
        }
        return request
    }

    /// Builds a query string and percent-encodes every character except letters, digits, and
    /// `-._~`. `URLComponents` leaves `;` and `+` unescaped. The API server's Go HTTP library reads
    /// `+` as a space and rejects any query that contains `;`. A shell command can contain both.
    static func encodedQuery(_ items: [URLQueryItem]) -> String {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
        func encode(_ text: String) -> String { text.addingPercentEncoding(withAllowedCharacters: allowed) ?? text }
        return items.map { "\(encode($0.name))=\(encode($0.value ?? ""))" }.joined(separator: "&")
    }

    /// Fetches a path and returns the body. A status outside 200–299 throws ``TransportError/status(_:message:)``
    /// with the API server's message.
    public func get(path: String, query: [URLQueryItem] = [], accept: String = "application/json") async throws -> Data {
        try await send(try await request(path: path, query: query, accept: accept))
    }

    /// Sends a request with a body, such as a PATCH or a DELETE. Errors are the same as ``get(path:query:accept:)``.
    public func send(
        method: String, path: String, query: [URLQueryItem] = [], body: Data? = nil,
        contentType: String = "application/json", accept: String = "application/json"
    ) async throws -> Data {
        var request = try await request(path: path, query: query, accept: accept)
        request.httpMethod = method
        request.httpBody = body
        if body != nil { request.setValue(contentType, forHTTPHeaderField: "Content-Type") }
        return try await send(request)
    }

    /// Streams a response body line by line, for logs and watches. The request has no timeout,
    /// since a quiet container sends nothing for as long as it likes.
    public func lines(path: String, query: [URLQueryItem], accept: String = "*/*") async throws -> AsyncThrowingStream<String, Error> {
        var request = try await request(path: path, query: query, accept: accept)
        request.timeoutInterval = .infinity
        let (bytes, response) = try await session.bytes(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            var body = Data()
            for try await byte in bytes.prefix(4096) { body.append(byte) }
            let status = try? JSONDecoder().decode(StatusBody.self, from: body)
            throw TransportError.status(http.statusCode, message: status?.message ?? HTTPURLResponse.localizedString(forStatusCode: http.statusCode))
        }
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    for try await line in bytes.lines { continuation.yield(line) }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func send(_ request: URLRequest, retrying: Bool = true) async throws -> Data {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw TransportError.status(0, message: "no HTTP response") }
        // The API server can revoke an exec plugin's credential before it expires. On a 401, drop
        // the credential, get a new one from the plugin, and resend the request once, as kubectl does.
        if http.statusCode == 401, retrying, case .credentials(let credentials) = authentication, let sent = sentSecret(request) {
            await credentials.reject(sent)
            var resent = request
            resent.setValue(try await authorizationHeader(), forHTTPHeaderField: "Authorization")
            return try await send(resent, retrying: false)
        }
        guard (200..<300).contains(http.statusCode) else {
            // The server writes errors in the format that the request accepts. JSON is valid YAML, so
            // `YAMLDecoder` reads both formats.
            let status = try? YAMLDecoder().decode(StatusBody.self, from: data)
            throw TransportError.status(http.statusCode, message: status?.message ?? HTTPURLResponse.localizedString(forStatusCode: http.statusCode))
        }
        return data
    }

    /// Opens a WebSocket on a path. The caller resumes the task.
    public func webSocket(path: String, query: [URLQueryItem], protocols: [String]) async throws -> URLSessionWebSocketTask {
        // The API server answers 406 to an upgrade that asks for JSON.
        var request = try await request(path: path, query: query, accept: "*/*")
        request.setValue(protocols.joined(separator: ", "), forHTTPHeaderField: "Sec-WebSocket-Protocol")
        // A forwarded connection can sit idle for as long as its client likes.
        request.timeoutInterval = .infinity
        // URLSession only upgrades ws and wss URLs.
        if let url = request.url, var components = URLComponents(url: url, resolvingAgainstBaseURL: false) {
            components.scheme = components.scheme == "http" ? "ws" : "wss"
            request.url = components.url
        }
        return session.webSocketTask(with: request)
    }

    public func invalidate() {
        session.invalidateAndCancel()
    }

    /// Returns the `Authorization` header for the next request. For a plugin that prints a client
    /// certificate, it installs the certificate instead and returns nil.
    private func authorizationHeader() async throws -> String? {
        switch authentication {
        case .basic(let username, let password):
            return "Basic " + Data("\(username):\(password)".utf8).base64EncodedString()
        case .token(let token):
            return "Bearer \(token)"
        case .tokenFile(let path, let fallback):
            do {
                let token = String(decoding: try KubeconfigFile.Source.file(path).contents(), as: UTF8.self)
                return "Bearer \(token.trimmingCharacters(in: .whitespacesAndNewlines))"
            } catch {
                guard let fallback else { throw error }
                return "Bearer \(fallback)"
            }
        case .certificate:
            return nil
        case .credentials(let credentials):
            switch try await credentials.current().secret {
            case .token(let token):
                return "Bearer \(token)"
            case .certificate(let certificate, let key):
                try await install(certificate: certificate, key: key)
                return nil
            }
        }
    }

    /// Sets a plugin's certificate as the identity for client-certificate challenges. When the new
    /// certificate replaces an earlier one from the plugin, `install` also replaces the URLSession.
    /// `session.reset()` isn't enough, because requests after a reset reuse the old connection and
    /// skip the TLS handshake. Streams already open finish on the old session.
    private func install(certificate: String, key: String) async throws {
        let secret = Credential.Secret.certificate(certificate: certificate, key: key)
        guard identity.withLock({ $0.secret != secret }) else { return }
        let new = try Identity(certificate: Data(certificate.utf8), key: Data(key.utf8))
        let replaced = identity.withLock { current -> Bool in
            // Another request installed this certificate while this one built its identity.
            guard current.secret != secret else { return false }
            let replaced = current.secret != nil
            current = CurrentIdentity(identity: new, secret: secret)
            return replaced
        }
        if replaced {
            let old = sessions.withLock { session in
                defer { session = makeSession() }
                return session
            }
            old?.finishTasksAndInvalidate()
        }
    }

    /// Returns the plugin credential that `request` used: the bearer token in its `Authorization`
    /// header or, without that header, the installed certificate.
    private func sentSecret(_ request: URLRequest) -> Credential.Secret? {
        if let header = request.value(forHTTPHeaderField: "Authorization") {
            return header.hasPrefix("Bearer ") ? .token(String(header.dropFirst("Bearer ".count))) : nil
        }
        return identity.withLock(\.secret)
    }
}

/// The identity that `Transport` presents for client-certificate challenges, and the plugin
/// credential that `Transport` built it from. `secret` is nil for a certificate from the kubeconfig.
private struct CurrentIdentity {
    var identity: Identity?
    var secret: Credential.Secret?
}

public enum TransportError: Error, LocalizedError, Equatable {
    case badURL(String)
    case status(Int, message: String)
    case identity(String)

    public var errorDescription: String? {
        switch self {
        case .badURL(let path): "Can't build a URL for \(path)."
        case .status(let code, let message): "\(message) (HTTP \(code))"
        case .identity(let reason): "Can't use the client certificate: \(reason)"
        }
    }
}

private struct StatusBody: Decodable {
    let message: String?
}

extension Transport: URLSessionDelegate {
    public func urlSession(
        _ session: URLSession, didReceive challenge: URLAuthenticationChallenge
    ) async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        switch challenge.protectionSpace.authenticationMethod {
        case NSURLAuthenticationMethodClientCertificate:
            return identity.withLock(\.identity).map { (.useCredential, $0.credential) } ?? (.performDefaultHandling, nil)

        case NSURLAuthenticationMethodServerTrust:
            return trust.answer(challenge)

        default:
            return (.performDefaultHandling, nil)
        }
    }
}
