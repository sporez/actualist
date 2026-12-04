import Foundation
import Network
import Synchronization
import Testing
@testable import Actualist

/// `SimpleFINBridgeClient`'s redirect handling over real sockets, where URLSession's own redirect
/// handling is in play. Hop-by-hop behavior against Actual's server is the `simplefin-server`
/// oracle (`SimpleFINServerOracleReplayTests`); these prove the transport hands each 3xx answer to
/// the client instead of following it.
@Suite(.serialized)
struct SimpleFINBridgeRedirectTests {
    private static let accounts = #"{"errors": [], "accounts": []}"#

    private func client(at base: URL) -> SimpleFINBridgeClient {
        SimpleFINBridgeClient(baseURL: base.appending(path: "user"), username: "user", password: "secret")
    }

    @Test func redirectToAnotherOriginArrivesWithoutTheSignIn() async throws {
        let mirror = try LocalHTTPServer { _ in .init(status: 200, body: Self.accounts) }
        try await mirror.start()
        defer { mirror.stop() }
        let target = mirror.url.appending(path: "elsewhere").absoluteString
        let bridge = try LocalHTTPServer { _ in .init(status: 302, location: target) }
        try await bridge.start()
        defer { bridge.stop() }

        _ = try await client(at: bridge.url).remoteAccounts()

        #expect(bridge.requests.count == 1)
        #expect(bridge.requests[0].hasPrefix("GET /user/accounts?"))
        #expect(bridge.requests[0].lowercased().contains("authorization: basic "))
        #expect(mirror.requests.count == 1)
        #expect(mirror.requests[0].hasPrefix("GET /elsewhere "))
        #expect(!mirror.requests[0].lowercased().contains("authorization:"))
    }

    @Test func sixthRedirectFailsAfterSixRequestsAllSignedIn() async throws {
        let bridge = try LocalHTTPServer { _ in .init(status: 302, location: "/again") }
        try await bridge.start()
        defer { bridge.stop() }

        await #expect(throws: SimpleFINBridgeError.tooManyRedirects) {
            _ = try await client(at: bridge.url).remoteAccounts()
        }

        #expect(bridge.requests.count == SimpleFINBridgeClient.maximumRedirects + 1)
        #expect(bridge.requests.allSatisfy { $0.lowercased().contains("authorization: basic ") })
    }

    /// The reader's `followsRedirects: false` is what the claim and every hop rely on.
    @Test func readerHandsBackTheRedirectOnlyWhenToldNotToFollow() async throws {
        let mirror = try LocalHTTPServer { _ in .init(status: 200, body: Self.accounts) }
        try await mirror.start()
        defer { mirror.stop() }
        let target = mirror.url.appending(path: "elsewhere").absoluteString
        let bridge = try LocalHTTPServer { _ in .init(status: 302, location: target) }
        try await bridge.start()
        defer { bridge.stop() }
        let session = URLSession(configuration: ActualServerSyncClient.secureSessionConfiguration())
        defer { session.invalidateAndCancel() }

        let (_, held) = try await LimitedResponseReader.data(
            for: URLRequest(url: bridge.url.appending(path: "start")),
            session: session,
            followsRedirects: false,
            maximumBytes: 1_024
        )
        #expect((held as? HTTPURLResponse)?.statusCode == 302)
        #expect(mirror.requests.isEmpty)

        let (_, followed) = try await LimitedResponseReader.data(
            for: URLRequest(url: bridge.url.appending(path: "start")),
            session: session,
            maximumBytes: 1_024
        )
        #expect((followed as? HTTPURLResponse)?.statusCode == 200)
        #expect(mirror.requests.count == 1)
    }
}

/// A loopback HTTP server that answers every request from a closure and records the request text.
private final class LocalHTTPServer: Sendable {
    struct Reply {
        var status: Int
        var location: String?
        var body = ""
    }

    private let listener: NWListener
    private let queue = DispatchQueue(label: "Actualist.SimpleFINBridgeRedirectTests")
    private let log = Mutex([String]())
    private let reply: @Sendable (String) -> Reply

    init(reply: @escaping @Sendable (String) -> Reply) throws {
        // Bind the exact address the tests call, as the custom-header redirect tests do.
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
        self.reply = reply
    }

    var url: URL { URL(string: "http://127.0.0.1:\(listener.port!.rawValue)")! }
    var requests: [String] { log.withLock { $0 } }

    func start() async throws {
        try await withCheckedThrowingContinuation { (settled: CheckedContinuation<Void, any Error>) in
            let resumed = Mutex(false)
            @Sendable func settle(_ result: Result<Void, any Error>) {
                guard resumed.withLock({ done in
                    defer { done = true }
                    return !done
                }) else { return }
                settled.resume(with: result)
            }
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready: settle(.success(()))
                case .failed(let error): settle(.failure(error))
                case .cancelled: settle(.failure(URLError(.cancelled)))
                default: break
                }
            }
            listener.newConnectionHandler = { [self] connection in
                connection.start(queue: queue)
                receive(connection, collected: Data())
            }
            listener.start(queue: queue)
        }
    }

    func stop() { listener.cancel() }

    private func receive(_ connection: NWConnection, collected: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [self] data, _, isComplete, error in
            var collected = collected
            if let data { collected.append(data) }
            if let text = String(data: collected, encoding: .utf8), text.contains("\r\n\r\n") {
                log.withLock { $0.append(text) }
                send(reply(text), on: connection)
            } else if isComplete || error != nil {
                connection.cancel()
            } else {
                receive(connection, collected: collected)
            }
        }
    }

    private func send(_ reply: Reply, on connection: NWConnection) {
        var head = "HTTP/1.1 \(reply.status) Stub\r\nContent-Type: application/json\r\n"
        head += "Content-Length: \(reply.body.utf8.count)\r\nConnection: close\r\n"
        if let location = reply.location { head += "Location: \(location)\r\n" }
        connection.send(content: Data((head + "\r\n" + reply.body).utf8), completion: .contentProcessed { _ in
            connection.cancel()
        })
    }
}
