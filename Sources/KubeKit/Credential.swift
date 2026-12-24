import Foundation
import SwiftkubeClient

/// A credential from a kubeconfig exec plugin or an OIDC provider. It holds a bearer token or a
/// client certificate, and the time the credential expires.
public struct Credential: Sendable, Equatable {
    public enum Secret: Sendable, Equatable {
        case token(String)
        /// A PEM certificate and its PEM private key.
        case certificate(certificate: String, key: String)
    }

    public let secret: Secret
    /// The time the credential expires. It's nil when the plugin or provider doesn't return an
    /// expiry time, and Binnacle then uses the credential until the API server rejects it.
    public let expiry: Date?

    public init(secret: Secret, expiry: Date?) {
        self.secret = secret
        self.expiry = expiry
    }

    /// Decodes the plugin's standard output, an `ExecCredential` object of any
    /// `client.authentication.k8s.io` version.
    public init(json: Data) throws {
        let output: Output
        do {
            output = try JSONDecoder().decode(Output.self, from: json)
        } catch {
            throw ExecPluginError.badOutput("The plugin didn't print an ExecCredential.")
        }
        guard let status = output.status else { throw ExecPluginError.badOutput("The plugin's ExecCredential has no status.") }
        if let token = status.token {
            secret = .token(token)
        } else if let certificate = status.clientCertificateData, let key = status.clientKeyData {
            secret = .certificate(certificate: certificate, key: key)
        } else {
            throw ExecPluginError.badOutput("The plugin's ExecCredential has neither a token nor a client certificate and key.")
        }
        expiry = try status.expirationTimestamp.map { text in
            guard let date = Self.date(text) else { throw ExecPluginError.badOutput("The plugin's expiry \(text) isn't an RFC 3339 time.") }
            return date
        }
    }

    /// Returns true when the credential expires within 30 seconds, so Binnacle fetches a new
    /// one before the next request. The margin keeps a token from expiring while a request is in flight.
    public func needsRefresh(now: Date) -> Bool {
        guard let expiry else { return false }
        return now >= expiry.addingTimeInterval(-30)
    }

    private static func date(_ text: String) -> Date? {
        (try? Date(text, strategy: .iso8601)) ?? (try? Date(text, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)))
    }

    private struct Output: Decodable {
        let status: Status?
    }

    private struct Status: Decodable {
        let token: String?
        let clientCertificateData: String?
        let clientKeyData: String?
        let expirationTimestamp: String?
    }
}

public enum ExecPluginError: Error, LocalizedError, Equatable {
    case notFound(String, installHint: String?)
    case failed(String, status: Int32, message: String)
    case timedOut(String)
    case badOutput(String)
    /// The context needs a credential plugin, and an iOS app can't start another program.
    case unsupported(String)

    public var errorDescription: String? {
        switch self {
        case .notFound(let command, let hint):
            "Binnacle can't find the credential plugin \(command) on your login shell's PATH." + (hint.map { " \($0)" } ?? "")
        case .failed(let command, let status, let message):
            "The credential plugin \(command) exited with status \(status)" + (message.isEmpty ? "." : ": \(message)")
        case .timedOut(let command):
            "The credential plugin \(command) didn't finish within a minute."
        case .badOutput(let reason):
            reason
        case .unsupported(let command):
            "This context signs in with the credential plugin \(command). Plugins run only on a Mac."
        }
    }
}
