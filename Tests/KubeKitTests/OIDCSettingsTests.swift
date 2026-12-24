import Foundation
import Testing
@testable import KubeKit

@Suite struct OIDCSettingsTests {
    private static let required = [
        "get-token", "--oidc-issuer-url=https://id.example/dex", "--oidc-client-id=lab", "--oidc-client-secret=invented",
        "--grant-type=client-credentials",
    ]

    private func settings(_ arguments: [String]) throws -> OIDCSettings? {
        try OIDCSettings(arguments: arguments)
    }

    @Test func readsTheProviderAndClient() throws {
        let settings = try #require(try settings(Self.required))
        #expect(settings.issuer.absoluteString == "https://id.example/dex")
        #expect(settings.clientID == "lab")
        #expect(settings.clientSecret == "invented")
        #expect(settings.scopes == ["openid"])
        #expect(!settings.usesAccessToken)
        #expect(!settings.skipsVerification)
        #expect(settings.certificateAuthorities == nil)
    }

    @Test func readsAValueFromTheNextArgument() throws {
        let settings = try #require(try settings([
            "oidc-login", "get-token", "--oidc-use-access-token", "--oidc-issuer-url", "https://id.example/dex",
            "--oidc-client-id", "lab", "--grant-type", "client-credentials", "-v1",
        ]))
        #expect(settings.clientID == "lab")
        #expect(settings.clientSecret == nil)
        #expect(settings.usesAccessToken)
    }

    @Test func aBooleanFlagCanBeTurnedOff() throws {
        let settings = try #require(try settings(Self.required + ["--oidc-use-access-token=false", "--insecure-skip-tls-verify=true"]))
        #expect(!settings.usesAccessToken)
        #expect(settings.skipsVerification)
    }

    @Test func scopesCanBeRepeatedOrSeparatedByCommas() throws {
        let settings = try #require(try settings(Self.required + ["--oidc-extra-scope=email,groups", "--oidc-extra-scope=openid"]))
        #expect(settings.scopes == ["openid", "email", "groups"])
    }

    @Test func readsParametersAndHeaders() throws {
        let settings = try #require(try settings(Self.required + [
            "--oidc-auth-request-extra-params=audience=a,b", "--oidc-auth-request-extra-params=x=1,y=2", "--oidc-request-header=X-Team=infra",
        ]))
        #expect(settings.parameters == ["audience": "a,b", "x": "1", "y": "2"])
        #expect(settings.headers == ["X-Team": "infra"])
    }

    /// On Linux, the `base64` command breaks its output into lines. kubelogin accepts the line breaks.
    @Test(arguments: [Data.Base64EncodingOptions(), .lineLength76Characters])
    func readsAnInlineCertificateAuthority(encoding: Data.Base64EncodingOptions) throws {
        let text = try fixture("client-cert", extension: "pem").base64EncodedString(options: encoding)
        let settings = try #require(try settings(Self.required + ["--certificate-authority-data=\(text)"]))
        #expect(settings.certificateAuthorities?.count == 1)
    }

    @Test(arguments: [
        ["eks", "get-token", "--cluster-name", "lab"],
        ["get-token", "--login", "azurecli", "--server-id", "invented"],
        [],
    ])
    func anotherPluginsArgumentsReturnNil(arguments: [String]) throws {
        #expect(try settings(arguments) == nil)
    }

    @Test(arguments: [
        (["--grant-type=password"], ImportProblem.grant("password")),
        (["--grant-type=device-code"], .grant("device-code")),
        (["--grant-type=auto", "--username=alice"], .grant("password")),
        (["--grant-type=auto"], .grant("authcode")),
        (["--certificate-authority=/certs/ca.pem"], .file("/certs/ca.pem")),
        (["--oidc-client-id="], .invalidSettings),
        (["--oidc-issuer-url=not a url"], .invalidSettings),
        (["--certificate-authority-data=%"], .invalidSettings),
        // This value is valid base64 but doesn't contain a certificate.
        (["--certificate-authority-data=aW52ZW50ZWQ="], .invalidSettings),
    ])
    func unusableSettingsThrowAnImportProblem(extra: [String], problem: ImportProblem) {
        #expect(throws: problem) { try settings(Self.required + extra) }
    }

    @Test func certificateFilesAreCopiedIntoTheArguments() throws {
        let arguments = ["oidc-login"] + Self.required + ["--certificate-authority", "/certs/ca.pem", "--certificate-authority=/certs/gone.pem", "--oidc-use-access-token"]
        let inlined = OIDCSettings.inliningCertificates(in: arguments) { $0 == "/certs/ca.pem" ? Data("invented".utf8) : nil }
        #expect(inlined == ["oidc-login"] + Self.required + [
            "--certificate-authority-data=aW52ZW50ZWQ=", "--certificate-authority=/certs/gone.pem", "--oidc-use-access-token",
        ])
    }
}
