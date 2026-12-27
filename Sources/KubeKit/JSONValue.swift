import Foundation

/// A decoded JSON document. Binnacle reads objects of any kind, including custom resources it
/// has no Swift type for, so it walks them by key.
@dynamicMemberLookup
public enum JSONValue: Sendable, Equatable, Decodable {
    case null
    case bool(Bool)
    case integer(Int)
    /// A fraction, or a whole number outside the range of `Int`, which can lose digits.
    case number(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Double.self) {
            // `Double` rounds whole numbers above 2^53, so decode those again as `Int`. Don't decode
            // larger numbers as `Int`. Yams reads `12:30` as a base-60 number, and crashes if the
            // result overflows.
            if (0x1p53...0x1p63).contains(value.magnitude), let exact = try? container.decode(Int.self) {
                self = .integer(exact)
            } else {
                self = Int(exactly: value).map(JSONValue.integer) ?? .number(value)
            }
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([JSONValue].self) {
            self = .array(value)
        } else {
            self = .object(try container.decode([String: JSONValue].self))
        }
    }

    public init(json: Data) throws {
        self = try JSONDecoder().decode(JSONValue.self, from: json)
    }

    /// A missing key reads as `.null`, so a chain such as `pod.status.phase.string` needs no unwrapping.
    public subscript(key: String) -> JSONValue {
        if case .object(let members) = self { members[key] ?? .null } else { .null }
    }

    public subscript(dynamicMember key: String) -> JSONValue { self[key] }

    public var string: String? {
        if case .string(let value) = self { value } else { nil }
    }

    public var int: Int? {
        if case .integer(let value) = self { value } else { nil }
    }

    public var bool: Bool? {
        if case .bool(let value) = self { value } else { nil }
    }

    public var array: [JSONValue] {
        if case .array(let values) = self { values } else { [] }
    }

    public var members: [String: JSONValue] {
        if case .object(let members) = self { members } else { [:] }
    }

    /// A one-line rendering for a description row. Strings print bare, the rest as compact JSON.
    public var summary: String {
        switch self {
        case .null: ""
        case .bool(let value): value ? "true" : "false"
        case .integer(let value): String(value)
        case .number(let value): String(value)
        case .string(let value): value
        case .array(let values): values.map(\.summary).joined(separator: ", ")
        case .object(let members): members.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value.summary)" }.joined(separator: ", ")
        }
    }
}
