import Foundation
import Security

/// The OIDC provider and client that a kubeconfig user signs in with, read from the arguments of
/// its kubelogin command. Those arguments are the only place a kubeconfig stores these settings.
///
/// On iPhone and iPad, Binnacle can't run kubelogin, so it signs in with these settings.
///
/// `SecCertificate` isn't marked `Sendable`, but it's immutable, so threads can share it.
struct OIDCSettings: @unchecked Sendable {
    enum Grant: Equatable {
        /// The client signs in with its own secret.
        case clientCredentials
        /// The user signs in on the provider's page, which then redirects to the first of these URLs
        /// that Binnacle can listen on.
        case browser(redirects: [URL], usesPKCE: Bool)
    }

    let grant: Grant
    let issuer: URL
    let clientID: String
    let clientSecret: String?
    let scopes: [String]
    /// Whether the API server expects the access token instead of the ID token.
    let usesAccessToken: Bool
    /// Extra parameters for the provider, such as `audience`.
    let parameters: [String: String]
    let headers: [String: String]
    /// The certificates to trust for the provider. When this is nil, Binnacle trusts the system's
    /// certificate authorities.
    let certificateAuthorities: [SecCertificate]?
    let skipsVerification: Bool

    /// Returns nil when the arguments aren't for kubelogin. The command's name isn't enough to identify
    /// kubelogin, because kubectl can start it as `kubectl oidc-login` and Azure has another plugin
    /// with the same name. Throws an ``ImportProblem`` when Binnacle can't sign in with the settings.
    init?(arguments: [String]) throws(ImportProblem) {
        guard let flags = KubeloginFlags(arguments) else { return nil }
        let username = flags["username"] ?? ""
        switch flags["grant-type"] ?? "auto" {
        case "client-credentials":
            grant = .clientCredentials
        case "auto" where username.isEmpty, "authcode":
            guard let redirects = Self.redirects(flags) else { throw ImportProblem.invalidSettings }
            grant = .browser(redirects: redirects, usesPKCE: flags["oidc-pkce-method"] != "no" || flags.isOn("oidc-use-pkce"))
        case let name:
            throw ImportProblem.grant(name == "auto" ? "password" : name)
        }
        guard let issuer = flags["oidc-issuer-url"].flatMap({ URL(string: $0, encodingInvalidCharacters: false) }), issuer.host() != nil,
            let clientID = flags["oidc-client-id"], !clientID.isEmpty
        else { throw ImportProblem.invalidSettings }
        if let file = flags.all("certificate-authority").first { throw ImportProblem.file(file) }

        self.issuer = issuer
        self.clientID = clientID
        clientSecret = flags["oidc-client-secret"].flatMap { $0.isEmpty ? nil : $0 }
        let extraScopes = flags.all("oidc-extra-scope").flatMap { $0.split(separator: ",").map(String.init) }
        scopes = ["openid"] + extraScopes.filter { $0 != "openid" }
        usesAccessToken = flags.isOn("oidc-use-access-token")
        parameters = flags.pairs("oidc-auth-request-extra-params")
        headers = flags.pairs("oidc-request-header")
        // Like kubelogin, this accepts base64 text with line breaks.
        let decoded = flags.all("certificate-authority-data").map { text in
            Data(base64Encoded: text.filter { !$0.isNewline }).flatMap(ServerTrust.anchors(pem:))
        }
        guard !decoded.contains(where: { $0 == nil }) else { throw ImportProblem.invalidSettings }
        certificateAuthorities = decoded.isEmpty ? nil : decoded.compactMap(\.self).flatMap(\.self)
        skipsVerification = flags.isOn("insecure-skip-tls-verify")
    }

    /// Returns the URLs that the provider can redirect to, in the order to try them. Returns nil when a
    /// port is invalid or the redirect URL isn't an `http` URL on this device, because Binnacle
    /// couldn't receive the redirect.
    private static func redirects(_ flags: KubeloginFlags) -> [URL]? {
        if let text = flags["oidc-redirect-url"], !text.isEmpty {
            guard let url = URL(string: text), url.scheme == "http", ["localhost", "127.0.0.1"].contains(url.host()),
                (1...65535).contains(url.port ?? 80)
            else { return nil }
            return [url]
        }
        let addresses = flags.all("listen-address").flatMap { $0.split(separator: ",").map(String.init) }
        let ports = addresses.compactMap { $0.split(separator: ":").last.flatMap { UInt16($0) } }
        guard ports.count == addresses.count, !ports.contains(0) else { return nil }
        return (ports.isEmpty ? [8000, 18000] : ports).compactMap { URL(string: "http://localhost:\($0)") }
    }

    /// Returns the arguments with the contents of each certificate file in place of its path. If `read`
    /// returns nil for a file, the argument still contains the path. For another plugin, this returns
    /// the arguments unchanged.
    static func inliningCertificates(in arguments: [String], read: (String) -> Data?) -> [String] {
        guard var flags = KubeloginFlags(arguments) else { return arguments }
        flags.replace("certificate-authority") { path in
            read((path as NSString).expandingTildeInPath).map { ("certificate-authority-data", $0.base64EncodedString()) }
        }
        return flags.arguments
    }
}

/// kubelogin's command line. A flag's value follows an equals sign or is the next argument, and a
/// Boolean flag can appear without a value.
private struct KubeloginFlags {
    private enum Argument {
        /// The value is nil when a Boolean flag appears without a value.
        case flag(name: String, value: String?)
        /// A subcommand or a one-letter flag.
        case other(String)
    }

    private static let booleans: Set = [
        "oidc-use-access-token", "force-refresh", "oidc-use-pkce", "insecure-skip-tls-verify", "tls-renegotiation-once",
        "tls-renegotiation-freely", "skip-open-browser", "add_dir_header", "alsologtostderr", "logtostderr", "one_output",
        "skip_headers", "skip_log_headers",
    ]

    private var parsed: [Argument] = []

    init?(_ arguments: [String]) {
        var rest = arguments[...]
        while let argument = rest.popFirst() {
            guard argument.hasPrefix("--") else {
                parsed.append(.other(argument))
                continue
            }
            let parts = argument.dropFirst(2).split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
            if parts.count == 2 {
                parsed.append(.flag(name: parts[0], value: parts[1]))
            } else {
                parsed.append(.flag(name: parts[0], value: Self.booleans.contains(parts[0]) ? nil : rest.popFirst()))
            }
        }
        guard arguments.contains("get-token"), self["oidc-issuer-url"] != nil else { return nil }
    }

    var arguments: [String] {
        parsed.map { argument in
            switch argument {
            case .flag(let name, let value): "--\(name)" + (value.map { "=\($0)" } ?? "")
            case .other(let text): text
            }
        }
    }

    /// Returns the flag's last value, because kubelogin uses the last value when a flag is repeated.
    subscript(name: String) -> String? { all(name).last }

    func all(_ name: String) -> [String] {
        parsed.compactMap { if case .flag(name, let value) = $0 { value } else { nil } }
    }

    func isOn(_ name: String) -> Bool {
        let last = parsed.last { if case .flag(name, _) = $0 { true } else { false } }
        guard case .flag(_, let value) = last else { return false }
        return ["1", "t", "true"].contains((value ?? "true").lowercased())
    }

    /// Reads `name=value` pairs. Like kubelogin, this splits a value at its commas only when the
    /// value has more than one equals sign.
    func pairs(_ name: String) -> [String: String] {
        let items = all(name).flatMap { text in
            text.count { $0 == "=" } > 1 ? text.split(separator: ",").map(String.init) : [text]
        }
        let pairs = items.compactMap { item -> (String, String)? in
            let parts = item.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
            return parts.count == 2 ? (parts[0], parts[1]) : nil
        }
        return Dictionary(pairs, uniquingKeysWith: { _, last in last })
    }

    /// Calls `change` with each value of the flag, and replaces the flag with the name and value that
    /// `change` returns. When `change` returns nil, the flag is unchanged.
    mutating func replace(_ name: String, change: (String) -> (name: String, value: String)?) {
        parsed = parsed.map { argument in
            guard case .flag(name, let value?) = argument, let new = change(value) else { return argument }
            return .flag(name: new.name, value: new.value)
        }
    }
}
