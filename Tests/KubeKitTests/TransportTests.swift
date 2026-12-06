import Foundation
import Testing
@testable import KubeKit

struct TransportTests {
    @Test func queryEncodingEscapesEveryReservedCharacter() {
        let query = Transport.encodedQuery([
            URLQueryItem(name: "command", value: "a=1; b+c & d/e?f"),
            URLQueryItem(name: "labelSelector", value: "app in (web,api),tier!=db"),
        ])
        #expect(query == "command=a%3D1%3B%20b%2Bc%20%26%20d%2Fe%3Ff&labelSelector=app%20in%20%28web%2Capi%29%2Ctier%21%3Ddb")
    }

    private func pem(_ name: String) throws -> String {
        let url = try #require(Bundle.module.url(forResource: name, withExtension: "pem", subdirectory: "Fixtures"))
        return try String(contentsOf: url, encoding: .utf8)
    }

    @Test func buildsAnIdentityFromAPluginsPEMCertificateAndKey() throws {
        let identity = try Identity(pem: pem("client-cert"), key: pem("client-key"))
        #expect(identity.credential.identity != nil)
    }

    @Test func aPEMThatDoesNotParseThrowsAnIdentityError() throws {
        #expect(throws: TransportError.identity("the plugin's certificate or key isn't valid PEM")) {
            try Identity(pem: "not a certificate", key: pem("client-key"))
        }
    }
}
