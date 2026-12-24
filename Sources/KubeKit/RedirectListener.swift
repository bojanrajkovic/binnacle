import Foundation
import Network
import OSLog
import Synchronization
#if canImport(UIKit)
import UIKit
#endif

/// Receives the provider's redirect at the end of a browser sign-in.
///
/// Providers allow kubelogin's clients to redirect only to `http://localhost`. iOS can't close the
/// sign-in page at that address, so this web server responds with a second redirect, to a URL with
/// Binnacle's own scheme. iOS then closes the page and passes that URL to Binnacle.
///
/// iOS closes a suspended app's sockets. If the user switches to another app, such as a password
/// manager, during the sign-in, the server can stop. It starts again each time Binnacle returns to
/// the foreground.
final class RedirectListener: Sendable {
    static let scheme = "binnacle-sign-in"

    let redirect: URL
    /// Nil after ``stop()``.
    private let socket: Mutex<Socket?>
    private let foregroundWatch = Mutex<Task<Void, Never>?>(nil)

    /// Listens on the first free port among the redirect URLs.
    init(redirects: [URL]) async throws {
        var problem: Error = OIDCError.noFreePort
        for redirect in redirects {
            do {
                socket = Mutex(try await Socket(redirect: redirect))
                self.redirect = redirect
                restartInForeground()
                return
            } catch {
                problem = error
            }
        }
        throw problem
    }

    func stop() {
        foregroundWatch.withLock { $0?.cancel() }
        socket.withLock { socket in
            socket?.listener.cancel()
            socket = nil
        }
    }

    /// Replaces the socket with a new one on the same port.
    func restart() async throws {
        guard let old = socket.withLock({ $0 }) else { return }
        await old.close()
        let new = try await Socket(redirect: redirect)
        let isStopped = socket.withLock { socket in
            if socket != nil { socket = new }
            return socket == nil
        }
        if isStopped { new.listener.cancel() }
    }

    private func restartInForeground() {
        #if canImport(UIKit)
        let task = Task { [weak self] in
            for await _ in NotificationCenter.default.notifications(named: UIApplication.willEnterForegroundNotification).map({ _ in }) {
                do {
                    try await self?.restart()
                } catch {
                    Logger(subsystem: "com.coderinserepeat.binnacle", category: "sign-in").error("failed to restart the redirect listener: \(error.localizedDescription, privacy: .public)")
                }
            }
        }
        foregroundWatch.withLock { $0 = task }
        #endif
    }

    /// A listening socket and a stream of its state changes.
    private struct Socket: Sendable {
        let listener: NWListener
        private let states: AsyncStream<NWListener.State>

        /// Opens the socket and waits until it's ready for connections.
        init(redirect: URL) async throws {
            let parameters = NWParameters.tcp
            // Only this device can connect.
            parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: UInt16(redirect.port ?? 80)) ?? 80)
            // The last sign-in's closed connections would otherwise keep the port busy for a minute.
            parameters.allowLocalEndpointReuse = true
            let listener = try NWListener(using: parameters)
            listener.newConnectionHandler = { connection in
                connection.start(queue: .global())
                RedirectListener.answer(connection, path: redirect.path, received: Data())
            }
            states = AsyncStream { continuation in
                listener.stateUpdateHandler = { state in
                    continuation.yield(state)
                    if case .cancelled = state { continuation.finish() }
                }
            }
            self.listener = listener
            listener.start(queue: .global())
            for await state in states {
                switch state {
                case .ready: return
                case .failed(let error), .waiting(let error):
                    listener.cancel()
                    throw error
                default: continue
                }
            }
            throw CancellationError()
        }

        /// Closes the socket and waits until the port is free.
        func close() async {
            listener.cancel()
            for await _ in states {}
        }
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
