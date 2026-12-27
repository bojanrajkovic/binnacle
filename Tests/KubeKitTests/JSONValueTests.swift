import Foundation
import Testing
import Yams
@testable import KubeKit

@Suite struct JSONValueTests {
    private func json(_ text: String) throws -> JSONValue { try JSONValue(json: Data(text.utf8)) }

    @Test(arguments: [("1", "1.0"), ("-3", "-3.0"), ("1000", "1e3")])
    func decodesAWholeNumberInAnyNotationAsAnInteger(integer: String, other: String) throws {
        let value = try json(integer)
        #expect(value.int == Int(integer))
        #expect(try json(other) == value)
        #expect(try YAMLDecoder().decode(JSONValue.self, from: other) == value)
    }

    @Test(arguments: ["123456789012345678", "9223372036854775807", "0.5", "1e+300"])
    func preservesEveryDigit(number: String) throws {
        #expect(try json(number).summary == number)
        #expect(try json(number).yaml == "\(number)\n")
        #expect(try YAMLDecoder().decode(JSONValue.self, from: number).summary == number)
    }

    /// Yams reads this text as a base-60 number that's too large for `Int`.
    @Test func decodesABase60NumberThatOverflows() throws {
        let value = try YAMLDecoder().decode(JSONValue.self, from: "1700000000000000000:99")
        #expect(value.int == nil)
    }
}
