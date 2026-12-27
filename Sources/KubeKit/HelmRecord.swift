import Foundation

/// One revision of a release, as Helm stores it in a Secret.
public struct HelmRecord: Sendable, Equatable {
    /// The chart's name and version, such as `ledger-1.9.0`.
    public let chart: String
    /// The YAML of every object that the revision installed, apart from hooks.
    public let manifest: String
    /// The values that override the chart's defaults, as YAML. Empty when the user set none.
    public let values: String
    /// The chart's notes, which `helm install` prints.
    public let notes: String
    /// Helm's description of the revision, such as `Upgrade complete`, or the error that made it fail.
    public let message: String

    public enum Problem: Error, LocalizedError {
        case unreadable

        public var errorDescription: String? { "Binnacle can't read the Helm record." }
    }

    /// Decodes a Secret. The Secret's `release` value is Base64-encoded twice, once by Helm and
    /// once by Kubernetes. The decoded data is gzipped JSON, or plain JSON when an old Helm version
    /// wrote the record.
    public init(secret: JSONValue) throws {
        guard let text = secret.data["release"].string.flatMap({ Data(base64Encoded: $0) }), let stored = Data(base64Encoded: text) else {
            throw Problem.unreadable
        }
        guard let json = try? JSONValue(json: Self.unzipped(stored)), let name = json.chart.metadata["name"].string, let version = json.chart.metadata.version.string else { throw Problem.unreadable }
        chart = "\(name)-\(version)"
        manifest = json.manifest.string ?? ""
        values = json.config.members.isEmpty ? "" : try json.config.yaml
        notes = json.info.notes.string ?? ""
        message = json.info["description"].string ?? ""
    }

    /// Unzips gzipped data and returns any other data as it is. Foundation reads only the DEFLATE data
    /// inside a gzip file, so this drops the header and the 8-byte trailer. Go's gzip writer, which
    /// Helm uses, adds no optional fields, so the header is always 10 bytes.
    private static func unzipped(_ data: Data) throws -> Data {
        guard data.starts(with: [0x1F, 0x8B, 0x08]) else { return data }
        guard data.count > 18, data[data.startIndex + 3] == 0 else { throw Problem.unreadable }
        return try (data.dropFirst(10).dropLast(8) as NSData).decompressed(using: .zlib) as Data
    }
}
