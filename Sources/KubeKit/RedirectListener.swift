import Foundation
import Network

/// Receives the provider's redirect at the end of a browser sign-in.
///
/// Providers allow kubelogin's clients to redirect only to `http://localhost`. iOS can't close the
/// sign-in page at that address, so this web server responds with a second redirect, to a URL with
/// Binnacle's own scheme. iOS then closes the page and passes that URL to Binnacle.
final class RedirectListener: Sendable {
    static let scheme = "binnacle-sign-in"

    let redirect: URL
    private let listener: NWListener

    /// Listens on the first free port among the redirect URLs.
    init(redirects: [URL]) async throws {
        var problem: Error = OIDCError.noFreePort
        for redirect in redirects {
            do {
                listener = try await Self.listen(for: redirect)
                self.redirect = redirect
                return
            } catch {
                problem = error
            }
        }
        throw problem
    }

    func stop() { listener.cancel() }

    private static func listen(for redirect: URL) async throws -> NWListener {
        let parameters = NWParameters.tcp
        // Only this device can connect.
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: UInt16(redirect.port ?? 80)) ?? 80)
        // The last sign-in's closed connections would otherwise keep the port busy for a minute.
        parameters.allowLocalEndpointReuse = true
        let listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { connection in
            connection.start(queue: .global())
            answer(connection, path: redirect.path, received: Data())
        }
        let states = AsyncStream<NWListener.State> { continuation in
            listener.stateUpdateHandler = { continuation.yield($0) }
        }
        listener.start(queue: .global())
        for await state in states {
            switch state {
            case .ready: return listener
            case .failed(let error), .waiting(let error):
                listener.cancel()
                throw error
            default: continue
            }
        }
        throw CancellationError()
    }

    private static func answer(_ connection: NWConnection, path: String, received: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, isComplete, error in
            let received = received + (data ?? Data())
            if let end = received.range(of: Data("\r\n".utf8)) {
                let line = String(decoding: received[..<end.lowerBound], as: UTF8.self)
                connection.send(content: Data(response(to: line, path: path).utf8), completion: .contentProcessed { _ in connection.cancel() })
            } else if isComplete || error != nil {
                connection.cancel()
            } else {
                answer(connection, path: path, received: received)
            }
        }
    }

    /// Returns the HTTP response for a request, given the request's first line. The response is a 404
    /// unless the request is a GET for `path`, because browsers also request paths such as
    /// `/favicon.ico`.
    static func response(to requestLine: String, path: String) -> String {
        let parts = requestLine.split(separator: " ")
        guard parts.count == 3, parts[0] == "GET", let target = URLComponents(string: String(parts[1])),
            target.path.trimmingPrefix("/") == path.trimmingPrefix("/")
        else { return "HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n" }
        let query = target.percentEncodedQuery.map { "?\($0)" } ?? ""
        return "HTTP/1.1 302 Found\r\nLocation: \(scheme)://done\(query)\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
    }
}
