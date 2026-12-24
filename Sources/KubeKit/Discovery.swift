import Foundation

extension ResourceType {
    /// Lists the types that the API server serves, with one request for each version of each API group.
    ///
    /// `get` fetches an API path. If the request for a group fails, `discover` passes the group
    /// version and the error to `skipped` and leaves out that group's types. An extension such as
    /// metrics-server serves its own group, so throwing the error would let one broken extension
    /// block the whole connection.
    static func discover(
        get: @escaping @Sendable (_ path: String) async throws -> Data,
        skipped: (_ groupVersion: String, _ error: Error) -> Void
    ) async throws -> [ResourceType] {
        async let core = JSONValue(json: get("/api"))
        async let groups = JSONValue(json: get("/apis"))
        let groupVersions = try await core.versions.array.compactMap(\.string)
            + groups.groups.array.flatMap(\.versions.array).compactMap(\.groupVersion.string)

        let lists = try await withThrowingTaskGroup(of: (Int, Result<[DiscoveredResource], Error>).self) { tasks in
            for (index, groupVersion) in groupVersions.enumerated() {
                tasks.addTask {
                    do {
                        let path = groupVersion.contains("/") ? "/apis/\(groupVersion)" : "/api/\(groupVersion)"
                        return (index, .success(try JSONValue(json: try await get(path)).resources.array.compactMap(DiscoveredResource.init)))
                    } catch where isGroupFailure(error) {
                        return (index, .failure(error))
                    }
                }
            }
            return try await tasks.reduce(into: [:]) { $0[$1.0] = $1.1 }
        }

        // The catalog keeps the first version of each type, so pass it the lists in the server's order.
        // The responses can arrive in any order.
        return catalog(from: groupVersions.enumerated().compactMap { index, groupVersion in
            switch lists[index] {
            case .success(let resources): return (groupVersion, resources)
            case .failure(let error): skipped(groupVersion, error)
            case nil: break
            }
            return nil
        })
    }

    /// Returns true for an error that affects one group: an HTTP error, a response that isn't JSON,
    /// or a request that timed out. HTTP 401 means that the server rejected the credential, and
    /// HTTP 429 means that the server has too many requests. Either error can affect any group, so
    /// skipping the group could hide built-in types such as Deployments.
    private static func isGroupFailure(_ error: Error) -> Bool {
        switch error {
        case TransportError.status(let code, _): code != 401 && code != 429
        case is DecodingError: true
        case let error as URLError: error.code == .timedOut
        default: false
        }
    }
}

extension DiscoveredResource {
    /// Reads an entry of an `APIResourceList`. Returns nil for an entry without a name or a kind.
    init?(_ json: JSONValue) {
        guard let name = json["name"].string, let kind = json.kind.string else { return nil }
        self.init(
            name: name, kind: kind, namespaced: json.namespaced.bool ?? false,
            shortNames: json.shortNames.array.compactMap(\.string), verbs: json.verbs.array.compactMap(\.string))
    }
}
