import Foundation
import NIOSSL
import Security
import SwiftkubeClient
import Synchronization

/// Sends the requests swiftkube has no call for: server-side tables and WebSocket streams.
///
/// It authenticates the same way the swiftkube client does, from the same `KubernetesClientConfig`:
/// a bearer token or basic credentials go in the `Authorization` header, and a client certificate
/// answers the TLS challenge. For a user with an exec plugin, `Transport` asks ``Credentials`` for
/// the current credential before each request, so the first request after a refresh uses the new
/// credential. When the plugin prints a new client certificate, `Transport` also replaces its
/// URLSession. A connection presents its client certificate
/// only in the TLS handshake, so later requests need new connections.
public final class Transport: NSObject, Sendable {
    public let baseURL: URL
    private let authentication: KubernetesClientAuthentication
    private let credentials: Credentials?
    private let identity: Mutex<CurrentIdentity>
    private let anchors: Anchors?
    private let skipsVerification: Bool
    // The session's delegate is `self`, so `init` makes the first session after `super.init`.
    private let sessions = Mutex<URLSession?>(nil)
    private var session: URLSession { sessions.withLock { $0! } }

    public init(config: KubernetesClientConfig, credentials: Credentials? = nil) throws {
        baseURL = config.masterURL
        authentication = config.authentication
        self.credentials = credentials
        skipsVerification = config.insecureSkipTLSVerify
        if case .x509(let certificate, let key) = config.authentication {
            identity = Mutex(CurrentIdentity(identity: try Identity(certificate: certificate, key: key), secret: nil))
        } else {
            identity = Mutex(CurrentIdentity(identity: nil, secret: nil))
        }
        if case .certificates(let roots)? = config.trustRoots {
            anchors = Anchors(certificates: try roots.compactMap { SecCertificateCreateWithData(nil, Data(try $0.toDERBytes()) as CFData) })
        } else {
            anchors = nil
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
    public func send(method: String, path: String, body: Data? = nil, contentType: String = "application/json") async throws -> Data {
        var request = try await request(path: path)
        request.httpMethod = method
        request.httpBody = body
        if body != nil { request.setValue(contentType, forHTTPHeaderField: "Content-Type") }
        return try await send(request)
    }

    /// Streams a response body line by line, for following logs. The request has no timeout,
    /// since a quiet container sends nothing for as long as it likes.
    public func lines(path: String, query: [URLQueryItem]) async throws -> AsyncThrowingStream<String, Error> {
        var request = try await request(path: path, query: query, accept: "*/*")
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
        if http.statusCode == 401, retrying, let credentials, let sent = sentSecret(request) {
            await credentials.reject(sent)
            var resent = request
            resent.setValue(try await authorizationHeader(), forHTTPHeaderField: "Authorization")
            return try await send(resent, retrying: false)
        }
        guard (200..<300).contains(http.statusCode) else {
            let status = try? JSONDecoder().decode(StatusBody.self, from: data)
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
        if let credentials {
            switch try await credentials.current().secret {
            case .token(let token):
                return "Bearer \(token)"
            case .certificate(let certificate, let key):
                try await install(certificate: certificate, key: key)
                return nil
            }
        }
        return switch authentication {
        case .basicAuth(let username, let password):
            "Basic " + Data("\(username):\(password)".utf8).base64EncodedString()
        case .bearer(let token):
            "Bearer \(token)"
        case .tokenFile(let source):
            source.token().map { "Bearer \($0)" }
        case .x509:
            nil
        }
    }

    /// Sets a plugin's certificate as the identity for client-certificate challenges. When the new
    /// certificate replaces an earlier one from the plugin, `install` also replaces the URLSession.
    /// `session.reset()` isn't enough, because requests after a reset reuse the old connection and
    /// skip the TLS handshake. Streams already open finish on the old session.
    private func install(certificate: String, key: String) async throws {
        let secret = ExecCredential.Secret.certificate(certificate: certificate, key: key)
        guard identity.withLock({ $0.secret != secret }) else { return }
        let new = try Identity(pem: certificate, key: key)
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
    private func sentSecret(_ request: URLRequest) -> ExecCredential.Secret? {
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
    var secret: ExecCredential.Secret?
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

/// Root certificates from the kubeconfig. `SecCertificate` is immutable and safe to share.
private struct Anchors: @unchecked Sendable {
    let certificates: [SecCertificate]
}

/// A client certificate and key as a `SecIdentity`, which is what URLSession needs.
struct Identity: @unchecked Sendable {
    let credential: URLCredential

    /// Builds an identity from the PEM text that an exec plugin prints.
    init(pem certificate: String, key: String) throws {
        do {
            try self.init(
                certificate: NIOSSLCertificate(bytes: Array(certificate.utf8), format: .pem),
                key: NIOSSLPrivateKey(bytes: Array(key.utf8), format: .pem))
        } catch let error as TransportError {
            throw error
        } catch {
            throw TransportError.identity("the plugin's certificate or key isn't valid PEM")
        }
    }

    init(certificate: NIOSSLCertificate, key: NIOSSLPrivateKey) throws {
        // Security.framework only builds an identity from PKCS#12, so the pair is packed into one
        // in memory. The passphrase protects nothing: the bytes never leave this function.
        let passphrase = UUID().uuidString
        let bundle = try NIOSSLPKCS12Bundle(certificateChain: [certificate], privateKey: key).serialize(passphrase: passphrase.utf8)
        let options: [CFString: Any] = [kSecImportExportPassphrase: passphrase, kSecImportToMemoryOnly: true]
        var items: CFArray?
        let status = SecPKCS12Import(Data(bundle) as CFData, options as CFDictionary, &items)
        guard status == errSecSuccess,
              let first = (items as? [[CFString: Any]])?.first,
              let value = first[kSecImportItemIdentity]
        else {
            throw TransportError.identity(SecCopyErrorMessageString(status, nil) as String? ?? "status \(status)")
        }
        // The dictionary's value is always a SecIdentity; CoreFoundation types can't be cast conditionally.
        credential = URLCredential(identity: value as! SecIdentity, certificates: nil, persistence: .forSession)
    }
}

extension Transport: URLSessionDelegate {
    public func urlSession(
        _ session: URLSession, didReceive challenge: URLAuthenticationChallenge
    ) async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        switch challenge.protectionSpace.authenticationMethod {
        case NSURLAuthenticationMethodClientCertificate:
            return identity.withLock(\.identity).map { (.useCredential, $0.credential) } ?? (.performDefaultHandling, nil)

        case NSURLAuthenticationMethodServerTrust:
            guard let trust = challenge.protectionSpace.serverTrust else { return (.performDefaultHandling, nil) }
            if skipsVerification { return (.useCredential, URLCredential(trust: trust)) }
            guard let anchors else { return (.performDefaultHandling, nil) }
            SecTrustSetAnchorCertificates(trust, anchors.certificates as CFArray)
            SecTrustSetAnchorCertificatesOnly(trust, true)
            return SecTrustEvaluateWithError(trust, nil) ? (.useCredential, URLCredential(trust: trust)) : (.cancelAuthenticationChallenge, nil)

        default:
            return (.performDefaultHandling, nil)
        }
    }
}
