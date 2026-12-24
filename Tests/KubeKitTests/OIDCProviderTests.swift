import AppAuthCore
import Foundation
import Testing
@testable import KubeKit

@Suite struct OIDCProviderTests {
    private let expiry = Date(timeIntervalSince1970: 1_800_000_000)

    private func response(_ parameters: [String: NSObject & NSCopying]) throws -> OIDTokenResponse {
        let endpoint = try #require(URL(string: "https://id.example/token"))
        let request = OIDTokenRequest(
            configuration: OIDServiceConfiguration(authorizationEndpoint: endpoint, tokenEndpoint: endpoint),
            grantType: "client_credentials", authorizationCode: nil, redirectURL: nil, clientID: "lab", clientSecret: "invented",
            scope: nil, refreshToken: nil, codeVerifier: nil, additionalParameters: nil)
        return OIDTokenResponse(request: request, parameters: parameters)
    }

    private var idToken: String {
        let parts = [#"{"alg":"none"}"#, #"{"iss":"https://id.example","sub":"lab","aud":"lab","iat":1799996400,"exp":1800000000}"#, "invented"]
        return parts.map {
            Data($0.utf8).base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
                .replacingOccurrences(of: "=", with: "")
        }.joined(separator: ".")
    }

    @Test func theIDTokenIsUsedUntilItExpires() throws {
        let response = try response(["id_token": idToken as NSString, "access_token": "access" as NSString, "expires_in": 60 as NSNumber])
        #expect(try OIDCProvider.credential(from: response, usesAccessToken: false) == Credential(secret: .token(idToken), expiry: expiry))
    }

    @Test func theAccessTokenIsUsedWhenTheFlagIsSet() throws {
        let response = try response(["id_token": idToken as NSString, "access_token": "access" as NSString, "expires_in": 60 as NSNumber])
        let credential = try OIDCProvider.credential(from: response, usesAccessToken: true)
        #expect(credential.secret == .token("access"))
        let left = try #require(credential.expiry).timeIntervalSinceNow
        #expect((50...60).contains(left))
    }

    @Test func anHTTPErrorDoesNotShowTheResponseBody() throws {
        let issuer = try #require(URL(string: "https://id.example"))
        let body = NSError(domain: OIDHTTPErrorDomain, code: 502, userInfo: [NSLocalizedDescriptionKey: "<html>"])
        let error = NSError(
            domain: OIDGeneralErrorDomain, code: OIDErrorCode.serverError.rawValue,
            userInfo: [NSLocalizedDescriptionKey: "Non-200 HTTP response (502)", NSUnderlyingErrorKey: body])
        #expect(OIDCError(error, issuer: issuer) == .failed(host: "id.example", reason: "Non-200 HTTP response (502)"))
    }

    @Test func aNetworkErrorShowsTheSystemsReason() throws {
        let issuer = try #require(URL(string: "https://id.example"))
        let cause = NSError(domain: NSURLErrorDomain, code: NSURLErrorTimedOut, userInfo: [NSLocalizedDescriptionKey: "The request timed out."])
        let error = NSError(domain: OIDGeneralErrorDomain, code: OIDErrorCode.networkError.rawValue, userInfo: [NSUnderlyingErrorKey: cause])
        #expect(OIDCError(error, issuer: issuer) == .failed(host: "id.example", reason: "The request timed out."))
    }

    @Test func aMissingIDTokenIsAnError() throws {
        let response = try response(["access_token": "access" as NSString])
        #expect(throws: OIDCError.missingToken("ID token")) { try OIDCProvider.credential(from: response, usesAccessToken: false) }
    }
}
