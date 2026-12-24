import Foundation
import Security
import Testing
@testable import KubeKit

/// The files in `Fixtures/keys` each contain a self-signed certificate and its private key. The
/// keys exist only for these tests.
@Suite struct CertificateTests {
    private func file(_ name: String) throws -> Data {
        try Data(contentsOf: #require(Bundle.module.url(forResource: name, withExtension: "pem", subdirectory: "Fixtures/keys")))
    }

    @Test(arguments: [
        "rsa-pkcs1", "rsa-pkcs8", "prime256v1-sec1", "prime256v1-pkcs8", "secp384r1-sec1", "secp384r1-pkcs8", "secp521r1-sec1", "secp521r1-pkcs8",
    ])
    func buildsAnIdentityFromEachKeyFormat(name: String) throws {
        let pem = try file(name)
        #expect(try Identity(certificate: pem, key: pem).credential.identity != nil)
    }

    @Test(arguments: [
        ("rsa-encrypted", "its private key is damaged, encrypted, or not an RSA or EC key"),
        ("ed25519", "its private key is damaged, encrypted, or not an RSA or EC key"),
        ("ml-dsa-65", "it has a post-quantum ML-DSA key, which Apple's TLS doesn't support"),
    ])
    func saysWhyAKeyCannotBeUsed(name: String, reason: String) throws {
        let pem = try file(name)
        #expect(throws: TransportError.identity(reason)) { try Identity(certificate: pem, key: pem) }
    }

    @Test(arguments: [("rsa-pkcs1", "rsa-pkcs8"), ("prime256v1-sec1", "rsa-pkcs1"), ("prime256v1-sec1", "secp384r1-sec1")])
    func rejectsAKeyThatBelongsToAnotherCertificate(certificate: String, key: String) throws {
        let (certificate, key) = (try file(certificate), try file(key))
        #expect(throws: TransportError.identity("its private key belongs to a different certificate")) {
            try Identity(certificate: certificate, key: key)
        }
    }

    /// Cuts each key's DER at several lengths, including some inside the header that `PEM` searches
    /// for.
    @Test(arguments: ["rsa-pkcs8", "secp384r1-pkcs8", "ml-dsa-65"])
    func rejectsATruncatedKey(name: String) throws {
        let text = String(decoding: try file(name), as: UTF8.self)
        let match = try #require(text.firstMatch(of: /-----BEGIN PRIVATE KEY-----([^-]*)-----END/))
        let der = try #require(Data(base64Encoded: String(match.1), options: .ignoreUnknownCharacters))
        for length in Array(0..<min(64, der.count)) + [der.count / 2, der.count - 1] {
            let pem = "-----BEGIN PRIVATE KEY-----\n\(der.prefix(length).base64EncodedString())\n-----END PRIVATE KEY-----\n"
            #expect(throws: TransportError.self) { try PEM.privateKey(in: Data(pem.utf8)) }
        }
    }

    @Test func sendsTheIntermediateCertificates() throws {
        let (leaf, intermediate) = (try file("prime256v1-sec1"), try file("rsa-pkcs1"))
        let identity = try Identity(certificate: leaf + intermediate, key: leaf)
        #expect(identity.credential.certificates.count == 1)
    }

    @Test func returnsNilUnlessEveryCertificateIsValid() throws {
        let (first, second) = (try file("rsa-pkcs1"), try file("ed25519"))
        let damaged = Data("-----BEGIN CERTIFICATE-----\naW52ZW50ZWQ=\n-----END CERTIFICATE-----\n".utf8)
        #expect(PEM.certificates(in: first + second)?.count == 2)
        let notBase64 = Data("-----BEGIN CERTIFICATE-----\nabcde\n-----END CERTIFICATE-----\n".utf8)
        #expect(PEM.certificates(in: first + damaged) == nil)
        #expect(PEM.certificates(in: first + notBase64) == nil)
        #expect(PEM.certificates(in: Data("not a certificate".utf8)) == nil)
    }

    @Test func readsPEMWithWindowsLineEndingsAndOtherText() throws {
        let text = String(decoding: try file("rsa-pkcs8"), as: UTF8.self).replacing("\n", with: "\r\n")
        let pem = Data("subject=CN=invented-user\r\n\(text)".utf8)
        #expect(try Identity(certificate: pem, key: pem).credential.identity != nil)
    }
}
