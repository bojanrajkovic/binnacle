import Foundation
import NIOSSL
import Security
import SwiftkubeClient

/// Sends the requests swiftkube has no call for: server-side tables and WebSocket streams.
///
/// It authenticates the same way the swiftkube client does, from the same `KubernetesClientConfig`:
/// a bearer token or basic credentials go in the `Authorization` header, and a client certificate
/// answers the TLS challenge. For a user with an exec plugin, `Transport` asks ``Credentials`` for
/// the current token before each request, so the first request after a refresh uses the new token.
public final class Transport: NSObject, Sendable {
    public let baseURL: URL
    private let authentication: KubernetesClientAuthentication
    private let credentials: Credentials?
    private let identity: Identity?
    private let anchors: Anchors?
    private let skipsVerification: Bool
    // URLSession retains its delegate, so the session is made after `super.init` and stored once.
    private nonisolated(unsafe) var session: URLSession!

    public init(config: KubernetesClientConfig, credentials: Credentials? = nil) throws {
        baseURL = config.masterURL
        authentication = config.authentication
        self.credentials = credentials
        skipsVerification = config.insecureSkipTLSVerify
        if case .x509(let certificate, let key) = config.authentication {
            identity = try Identity(certificate: certificate, key: key)
        } else {
            identity = nil
        }
        if case .certificates(let roots)? = config.trustRoots {
            anchors = Anchors(certificates: try roots.compactMap { SecCertificateCreateWithData(nil, Data(try $0.toDERBytes()) as CFData) })
        } else {
            anchors = nil
        }
        super.init()

        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 30
        configuration.httpMaximumConnectionsPerHost = 16
        session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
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
        // The API server can revoke an exec plugin's token before it expires. On a 401, drop the
        // token, get a new one from the plugin, and resend the request once, as kubectl does.
        if http.statusCode == 401, retrying, let credentials,
           let sent = request.value(forHTTPHeaderField: "Authorization"), sent.hasPrefix("Bearer ") {
            await credentials.reject(token: String(sent.dropFirst("Bearer ".count)))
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

    private func authorizationHeader() async throws -> String? {
        if let credentials, case .token(let token) = try await credentials.current().secret { return "Bearer \(token)" }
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

/// The kubeconfig's client certificate and key as a `SecIdentity`, which is what URLSession needs.
private struct Identity: @unchecked Sendable {
    let credential: URLCredential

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
            return identity.map { (.useCredential, $0.credential) } ?? (.performDefaultHandling, nil)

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
