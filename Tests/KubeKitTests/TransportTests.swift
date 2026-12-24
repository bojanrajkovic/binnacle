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
}
