import Foundation
import NIOSSL
import Security

/// The settings for checking a server's certificate. The check uses the kubeconfig's certificate
/// authorities or the system's, and `skipsVerification` turns it off.
///
/// `SecCertificate` isn't marked `Sendable`, but it's immutable, so threads can share it.
struct ServerTrust: @unchecked Sendable {
    /// When this is nil, Binnacle trusts the system's certificate authorities.
    let anchors: [SecCertificate]?
    let skipsVerification: Bool

    /// Decodes the certificates in PEM data. Returns nil when the data doesn't contain a valid certificate.
    static func anchors(pem: Data) -> [SecCertificate]? {
        let certificates = try? NIOSSLCertificate.fromPEMBytes(Array(pem))
            .compactMap { SecCertificateCreateWithData(nil, Data(try $0.toDERBytes()) as CFData) }
        return certificates?.isEmpty == false ? certificates : nil
    }

    func answer(_ challenge: URLAuthenticationChallenge) -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        guard let trust = challenge.protectionSpace.serverTrust else { return (.performDefaultHandling, nil) }
        if skipsVerification { return (.useCredential, URLCredential(trust: trust)) }
        guard let anchors else { return (.performDefaultHandling, nil) }
        SecTrustSetAnchorCertificates(trust, anchors as CFArray)
        SecTrustSetAnchorCertificatesOnly(trust, true)
        return SecTrustEvaluateWithError(trust, nil) ? (.useCredential, URLCredential(trust: trust)) : (.rejectProtectionSpace, nil)
    }
}
