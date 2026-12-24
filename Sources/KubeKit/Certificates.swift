import CryptoKit
import Foundation
import Security

/// Reads certificates and private keys from PEM text, the format that kubeconfigs and credential
/// plugins use.
enum PEM {
    /// One `BEGIN`/`END` block. `der` is the decoded text between the two lines, or empty when it
    /// isn't base64.
    private struct Block {
        let label: String
        let der: Data
    }

    private static func blocks(in pem: Data) -> [Block] {
        String(decoding: pem, as: UTF8.self)
            .matches(of: /-----BEGIN ([A-Z0-9 ]+)-----([\s\S]*?)-----END \1-----/)
            .map { match in
                Block(label: String(match.1), der: Data(base64Encoded: String(match.2), options: .ignoreUnknownCharacters) ?? Data())
            }
    }

    /// Returns the certificates in the order that they appear in `pem`. Returns nil if there are
    /// none, or if one is invalid.
    static func certificates(in pem: Data) -> [SecCertificate]? {
        let blocks = blocks(in: pem).filter { $0.label == "CERTIFICATE" }
        let certificates = blocks.compactMap { SecCertificateCreateWithData(nil, $0.der as CFData) }
        return certificates.isEmpty || certificates.count != blocks.count ? nil : certificates
    }

    /// Reads the first private key. It can be an RSA key, or an EC key on the P-256, P-384, or P-521 curve.
    static func privateKey(in pem: Data) throws -> SecKey {
        guard let block = blocks(in: pem).first(where: { $0.label.hasSuffix("PRIVATE KEY") }) else {
            throw TransportError.identity("its private key isn't valid PEM")
        }
        if let key = ecKey(block.der) ?? rsaKey(block.der) { return key }
        throw TransportError.identity(
            isMLDSA(block.der)
                ? "it has a post-quantum ML-DSA key, which Apple's TLS doesn't support"
                : "its private key is damaged, encrypted, or not an RSA or EC key")
    }

    /// Reads an EC private key in SEC 1 or PKCS#8 form. Returns nil for any other data.
    private static func ecKey(_ der: Data) -> SecKey? {
        let point = (try? P256.Signing.PrivateKey(derRepresentation: der))?.x963Representation
            ?? (try? P384.Signing.PrivateKey(derRepresentation: der))?.x963Representation
            ?? (try? P521.Signing.PrivateKey(derRepresentation: der))?.x963Representation
        return point.flatMap { key($0, type: kSecAttrKeyTypeECSECPrimeRandom) }
    }

    private static func rsaKey(_ der: Data) -> SecKey? {
        key(pkcs1(inPKCS8: der) ?? der, type: kSecAttrKeyTypeRSA)
    }

    private static func key(_ data: Data, type: CFString) -> SecKey? {
        SecKeyCreateWithData(data as CFData, [kSecAttrKeyType: type, kSecAttrKeyClass: kSecAttrKeyClassPrivate] as CFDictionary, nil)
    }

    /// Returns the PKCS#1 key inside a PKCS#8 RSA key, or nil for any other data. Security.framework
    /// reads only PKCS#1.
    ///
    /// A PKCS#8 key consists of a version, an algorithm identifier, and an octet string that
    /// contains the PKCS#1 key.
    private static func pkcs1(inPKCS8 der: Data) -> Data? {
        // The rsaEncryption algorithm identifier, then the octet string's tag.
        let header = Data([0x30, 0x0d, 0x06, 0x09, 0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 0x01, 0x01, 0x01, 0x05, 0x00, 0x04])
        guard let range = der.range(of: header), let length = der[range.upperBound...].first else { return nil }
        // DER stores a length of 128 or more in extra bytes. The low seven bits of the first byte
        // are the number of extra bytes.
        let extraBytes = length < 0x80 ? 0 : Int(length & 0x7f)
        return Data(der[range.upperBound...].dropFirst(1 + extraBytes))
    }

    /// Returns true if `der` contains the object identifier of ML-DSA-44, ML-DSA-65, or ML-DSA-87.
    /// The three identifiers differ only in the last byte.
    private static func isMLDSA(_ der: Data) -> Bool {
        let prefix = Data([0x06, 0x09, 0x60, 0x86, 0x48, 0x01, 0x65, 0x03, 0x04, 0x03])
        guard let range = der.range(of: prefix), let last = der[range.upperBound...].first else { return false }
        return (0x11...0x13).contains(last)
    }
}

/// A client certificate and its key, in the form that URLSession needs.
struct Identity: @unchecked Sendable {
    let credential: URLCredential

    /// Builds an identity from PEM data. The first certificate must match the key. URLSession sends
    /// any others to the server as intermediates.
    init(certificate: Data, key: Data) throws {
        guard let chain = PEM.certificates(in: certificate), let leaf = chain.first else {
            throw TransportError.identity("it isn't valid PEM")
        }
        guard let identity = SecIdentityCreate(nil, leaf, try PEM.privateKey(in: key)) else {
            throw TransportError.identity("its private key belongs to a different certificate")
        }
        // URLCredential crashes when `certificates` is an empty array.
        let intermediates = chain.count > 1 ? Array(chain.dropFirst()) : nil
        credential = URLCredential(identity: identity, certificates: intermediates, persistence: .forSession)
    }
}
