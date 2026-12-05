import Foundation
import Network
import Synchronization
import Testing
@testable import Actualist

@Suite(.serialized)
struct CustomHTTPHeaderRedirectTests {
    @Test(arguments: [301, 302, 303, 307, 308], [false, true])
    func bodylessRedirectsRespectEndpointOrigin(status: Int, headers: Bool) async throws {
        let receiver = try HeaderRedirectTestServer { _ in Self.response(body: #"{"methods":["password"]}"#) }
        try await receiver.start()
        defer { receiver.stop() }
        let origin = try HeaderRedirectTestServer { request in
            if request.contains(" /final ") { return Self.response(body: #"{"methods":["password"]}"#) }
            let target = request.contains(" /cross/") ? receiver.url.absoluteString : "/final"
            return Self.redirect(status: status, location: target)
        }
        try await origin.start()
        defer { origin.stop() }
        let fields = try Self.fields(origin.url, configured: headers)
        let same = ActualServerSyncClient(baseURL: origin.url.appending(path: "same"), customHeaders: fields, firstConnectionRetryDelays: [])
        let cross = ActualServerSyncClient(baseURL: origin.url.appending(path: "cross"), customHeaders: fields, firstConnectionRetryDelays: [])
        _ = try await same.loginMethods()
        await Self.expectRefusal { try await cross.loginMethods() }
        #expect(receiver.requests.isEmpty)
        let final = origin.requests.filter { $0.contains(" /final ") }
        #expect(final.count == 1)
        #expect(final[0].contains("GET /final "))
        if headers {
            #expect(final[0].lowercased().contains("authorization: bearer proxy-secret"))
            #expect(final[0].lowercased().contains("x-proxy-credential: proxy-secret"))
        }
    }

    @Test(arguments: [301, 302, 303, 307, 308], [false, true])
    func payloadsAndStreamedDownloadsNeverReachOtherServer(status: Int, headers: Bool) async throws {
        let receiver = try HeaderRedirectTestServer { _ in Self.response(body: "unexpected") }
        try await receiver.start()
        defer { receiver.stop() }
        let origin = try HeaderRedirectTestServer { _ in
            Self.redirect(status: status, location: receiver.url.absoluteString)
        }
        try await origin.start()
        defer { origin.stop() }
        let fields = try Self.fields(origin.url, configured: headers)
        let client = ActualServerSyncClient(baseURL: origin.url, customHeaders: fields, firstConnectionRetryDelays: [])
        await Self.expectRefusal { try await client.loginWithPassword(password: "login-sentinel") }
        await Self.expectRefusal {
            try await client.beginOpenIDLogin(
                returnURL: URL(string: "com.sporez.actualist://localhost/openid")!,
                firstTimeLoginPassword: "openid-sentinel"
            )
        }
        await Self.expectRefusal { try await client.userKey(fileID: "file-sentinel", token: "token-sentinel") }
        await Self.expectRefusal { try await client.sync(data: Data("sync-sentinel".utf8), token: "token-sentinel") }
        let destination = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: destination) }
        await Self.expectRefusal {
            try await client.downloadUserFile(fileID: "file-sentinel", token: "token-sentinel", to: destination)
        }
        #expect(!FileManager.default.fileExists(atPath: destination.path))
        let bank = ActualServerSimpleFINClient(baseURL: origin.url, customHeaders: fields)
        await Self.expectRefusal { try await bank.simpleFINStatus(fileID: "file-id", token: "token-sentinel") }
        await Self.expectRefusal { try await bank.simpleFINTransactions(fileID: "file-id",token: "token-sentinel", accountIDs: ["bank-sentinel"], startDates: ["2026-01-01"]) }
        #expect(receiver.requests.isEmpty)
        #expect(origin.requests.count == 7)
        #expect(origin.requests.contains { $0.contains("login-sentinel") })
        #expect(origin.requests.contains { $0.contains("openid-sentinel") })
        #expect(origin.requests.contains { $0.contains("sync-sentinel") })
        #expect(origin.requests.contains { $0.contains("bank-sentinel") })
        let actualTokenRequests = origin.requests.filter { $0.contains(" /sync/") || $0.contains(" /simplefin/") }
        #expect(actualTokenRequests.count == 5)
        #expect(actualTokenRequests.allSatisfy { $0.lowercased().contains("x-actual-token: token-sentinel") })
        #expect(origin.requests.filter { $0.contains("/sync/user-get-key") || $0.contains("/sync/download-user-file") }
            .allSatisfy { $0.lowercased().contains("x-actual-file-id: file-sentinel") })
    }

    @Test(arguments: [301, 302, 303, 307, 308])
    func registrationRequestsNeverReachOtherServer(status: Int) async throws {
        let receiver = try HeaderRedirectTestServer { _ in Self.response(body: "unexpected") }
        try await receiver.start()
        defer { receiver.stop() }
        let origin = try HeaderRedirectTestServer { _ in
            Self.redirect(status: status, location: receiver.url.absoluteString)
        }
        try await origin.start()
        defer { origin.stop() }
        let client = ActualServerFileRegistrationClient(baseURL: origin.url)
        await Self.expectRefusal {
            try await client.uploadUserFile(
                fileID: "file-sentinel", name: "Budget", groupID: nil,
                encryptMeta: nil, bytes: Data("upload-sentinel".utf8), token: "token-sentinel"
            )
        }
        await Self.expectRefusal {
            try await client.createUserKey(
                fileID: "file-sentinel", keyID: "key", keySalt: "salt", testContent: "content", token: "token-sentinel"
            )
        }
        await Self.expectRefusal { try await client.deleteUserFile(fileID: "file-sentinel", token: "token-sentinel") }
        #expect(receiver.requests.isEmpty)
        #expect(origin.requests.count == 3)
        #expect(origin.requests.allSatisfy { $0.lowercased().contains("x-actual-token: token-sentinel") })
    }

    @Test(arguments: [false, true])
    func sameOriginMultiHopPreservesPostAndActualHeaders(headers: Bool) async throws {
        let origin = try HeaderRedirectTestServer { request in
            if request.contains(" /start/") { return Self.redirect(status: 307, location: "/middle") }
            if request.contains(" /middle ") { return Self.redirect(status: 308, location: "/final") }
            return Self.response(body: "wire-response")
        }
        try await origin.start()
        defer { origin.stop() }
        let client = ActualServerSyncClient(baseURL: origin.url.appending(path: "start"), customHeaders: try Self.fields(origin.url, configured: headers), firstConnectionRetryDelays: [])
        #expect(try await client.sync(data: Data("wire-sentinel".utf8), token: "actual-token") == Data("wire-response".utf8))
        #expect(origin.requests.count == 3)
        for request in origin.requests {
            #expect(request.contains("POST "))
            #expect(request.contains("wire-sentinel"))
            #expect(request.lowercased().contains("x-actual-token: actual-token"))
            #expect(request.lowercased().contains("authorization: bearer proxy-secret") == headers)
            #expect(request.lowercased().contains("x-proxy-credential: proxy-secret") == headers)
        }
    }

    @Test(arguments: [302, 303])
    func sameOriginPostConversionUsesNativeGETWithoutBody(status: Int) async throws {
        let origin = try HeaderRedirectTestServer { request in
            request.contains(" /final ")
                ? Self.response(body: #"{"token":"login-ok"}"#)
                : Self.redirect(status: status, location: "/final")
        }
        try await origin.start()
        defer { origin.stop() }
        let client = ActualServerSyncClient(baseURL: origin.url, firstConnectionRetryDelays: [])

        _ = try await client.loginWithPassword(password: "login-sentinel")

        #expect(origin.requests.count == 2)
        #expect(origin.requests[0].contains("POST /account/login "))
        #expect(origin.requests[0].contains("login-sentinel"))
        #expect(origin.requests[1].contains("GET /final "))
        #expect(!origin.requests[1].contains("login-sentinel"))
        #expect(origin.requests[1].components(separatedBy: "\r\n\r\n").last == "")
    }

    @Test func sameOriginStreamAndSimpleFINKeepHeaders() async throws {
        let origin = try HeaderRedirectTestServer { request in
            if request.contains(" /download-final ") { return Self.response(body: "archive") }
            if request.contains(" /bank-final ") { return Self.response(body: #"{"configured":true}"#) }
            let location = request.contains("/sync/download-user-file") ? "/download-final" : "/bank-final"
            return Self.redirect(status: 307, location: location)
        }
        try await origin.start()
        defer { origin.stop() }
        let baseURL = origin.url.appending(path: "same")
        let fields = try Self.fields(origin.url, configured: true)
        let client = ActualServerSyncClient(baseURL: baseURL, customHeaders: fields, firstConnectionRetryDelays: [])
        let destination = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: destination) }
        try await client.downloadUserFile(fileID: "file", token: "actual-token", to: destination)
        #expect(try Data(contentsOf: destination) == Data("archive".utf8))
        let bank = ActualServerSimpleFINClient(baseURL: baseURL, customHeaders: fields)
        #expect(try await bank.simpleFINStatus(fileID: "file-id", token: "actual-token") == .configured)
        #expect(origin.requests.count == 4)
        let final = origin.requests.filter { $0.contains(" /download-final ") || $0.contains(" /bank-final ") }
        #expect(final.count == 2)
        #expect(final.allSatisfy { $0.lowercased().contains("authorization: bearer proxy-secret") })
        #expect(final.allSatisfy { $0.lowercased().contains("x-actual-token: actual-token") })
    }

    @Test func sameOriginThenCrossOriginStopsBeforeReceiver() async throws {
        let receiver = try HeaderRedirectTestServer { _ in Self.response(body: "unexpected") }
        try await receiver.start()
        defer { receiver.stop() }
        let origin = try HeaderRedirectTestServer { request in
            request.contains(" /final ")
                ? Self.redirect(status: 308, location: receiver.url.absoluteString)
                : Self.redirect(status: 307, location: "/final")
        }
        try await origin.start()
        defer { origin.stop() }
        let client = ActualServerSyncClient(baseURL: origin.url, firstConnectionRetryDelays: [])
        await Self.expectRefusal { try await client.sync(data: Data("wire-sentinel".utf8), token: "actual-token") }
        #expect(origin.requests.count == 2)
        #expect(receiver.requests.isEmpty)
    }

    private static func fields(_ url: URL, configured: Bool) throws -> HTTPHeaderFields {
        guard configured else { return .empty }
        return try HTTPHeaderFields(endpoint: EndpointCustomHTTPHeaders(url: url, headers: [
            .init(name: "X-Proxy-Credential", value: "proxy-secret"),
            .init(name: "Authorization", value: "Bearer proxy-secret")
        ]))
    }

    private static func response(body: String) -> String {
        "HTTP/1.1 200 OK\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
    }

    private static func redirect(status: Int, location: String) -> String {
        "HTTP/1.1 \(status) Redirect\r\nLocation: \(location)\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
    }

    private static func expectRefusal<T>(_ operation: () async throws -> T) async {
        do {
            _ = try await operation()
            Issue.record("Expected redirect refusal")
        } catch ActualAPIError.redirectRefused {
            #expect(!LocalFirstActualStore.isFailoverEligible(ActualAPIError.redirectRefused))
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }
}

/// Each server owns a private serial queue; the mutex protects observations read
/// by async tests while Network callbacks run on that queue. Every response is
/// tagged with this instance's identity, and `start()` probes the bound URL:
/// if anything other than this listener answers, the failure is loud and
/// self-explaining instead of surfacing later as a foreign HTTP error from an
/// unidentified service (the 404 flake observed 2026-09-25).
private final class HeaderRedirectTestServer: Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "Actualist.HeaderRedirectTest")
    private let state = Mutex((ready: false, requests: [String]()))
    private let listenerSettled = TestLatch()
    private let identity = UUID().uuidString
    private let response: @Sendable (String) -> String

    init(response: @escaping @Sendable (String) -> String) throws {
        // Bind the exact address the tests call. A wildcard bind left 127.0.0.1
        // on the same port free for another socket, which the probe then reached.
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
        self.response = response
    }

    var url: URL { URL(string: "http://127.0.0.1:\(listener.port!.rawValue)")! }
    var requests: [String] { state.withLock { $0.requests } }

    func start() async throws {
        listener.stateUpdateHandler = { [self] update in
            switch update {
            case .ready:
                state.withLock { $0.ready = true }
                listenerSettled.trip()
            case .failed, .cancelled:
                listenerSettled.trip()
            default:
                break
            }
        }
        listener.newConnectionHandler = { [self] connection in
            connection.start(queue: queue)
            receive(connection, collected: Data())
        }
        listener.start(queue: queue)
        let settled = listenerSettled
        // Setup only: the listener must report ready before the test proceeds.
        // The wait stays off the main actor. withTimeLimit runs its operation
        // on the main actor, and a full parallel run keeps the main thread busy
        // for longer than ten seconds, so the listener was ready on time while
        // its waiter could not resume. Ten seconds matches the suite's other
        // watchdogs.
        let watchdog = Task {
            do { try await Task.sleep(for: TestWait.defaultTimeout) } catch { return }
            settled.trip()
        }
        await withTaskCancellationHandler {
            await settled.wait()
        } onCancel: {
            settled.trip()
        }
        watchdog.cancel()
        guard state.withLock({ $0.ready }) else { throw URLError(.timedOut) }
        try await proveOwnership()
    }

    /// Confirms the bound URL is answered by THIS listener, not a foreign
    /// service. Uses a raw NWConnection so the probe can never follow the
    /// server's redirect responses and pollute recorded requests; the probe
    /// request itself is deliberately not recorded.
    private func proveOwnership() async throws {
        let port = listener.port!
        let connection = NWConnection(host: "127.0.0.1", port: port, using: .tcp)
        defer { connection.cancel() }
        try await withCheckedThrowingContinuation { (ready: CheckedContinuation<Void, Error>) in
            let resumed = Mutex(false)
            connection.stateUpdateHandler = { update in
                let shouldResume = resumed.withLock { flag -> Bool in
                    guard !flag else { return false }
                    flag = true
                    return true
                }
                guard shouldResume else { return }
                switch update {
                case .ready:
                    ready.resume()
                case .failed(let error), .waiting(let error):
                    ready.resume(throwing: error)
                default:
                    resumed.withLock { $0 = false }
                }
            }
            connection.start(queue: queue)
        }
        let request = Data("GET /__probe__ HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\n\r\n".utf8)
        try await withCheckedThrowingContinuation { (sent: CheckedContinuation<Void, Error>) in
            connection.send(content: request, completion: .contentProcessed { error in
                if let error { sent.resume(throwing: error) } else { sent.resume() }
            })
        }
        let body = try await withCheckedThrowingContinuation { (received: CheckedContinuation<Data, Error>) in
            Self.receiveToEnd(connection, collected: Data(), into: received)
        }
        let marker = String(decoding: body, as: UTF8.self)
            .split(separator: "\r\n")
            .first { $0.lowercased().hasPrefix("x-test-server:") }
            .map { $0.dropFirst("x-test-server:".count).trimmingCharacters(in: .whitespaces) }
        guard marker == identity else {
            struct ProbeError: LocalizedError {
                let identity: String
                let marker: String?
                var errorDescription: String? {
                    "test-server loopback probe answered by a foreign service (marker: \(marker ?? "none"), expected: \(identity))"
                }
            }
            throw ProbeError(identity: identity, marker: marker)
        }
    }

    /// Resumes `received` with every byte the connection delivers before it
    /// completes.
    private static func receiveToEnd(
        _ connection: NWConnection, collected: Data, into received: CheckedContinuation<Data, Error>
    ) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { data, _, complete, error in
            var bytes = collected
            if let data { bytes.append(data) }
            if let error {
                received.resume(throwing: error)
            } else if complete {
                received.resume(returning: bytes)
            } else {
                receiveToEnd(connection, collected: bytes, into: received)
            }
        }
    }

    /// Inserts this listener's identity header directly after the status
    /// line so any response can be proven to come from this instance.
    private func taggedResponse(_ request: String) -> String {
        let raw = response(request)
        guard let statusLineEnd = raw.firstRange(of: "\r\n") else { return raw }
        return raw.replacingCharacters(in: statusLineEnd, with: "\r\nX-Test-Server: \(identity)\r\n")
    }

    func stop() {
        listener.cancel()
        listener.newConnectionHandler = nil
        listener.stateUpdateHandler = nil
    }

    private func receive(_ connection: NWConnection, collected: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [self] data, _, complete, error in
            var bytes = collected
            if let data { bytes.append(data) }
            let headerEnd = bytes.range(of: Data("\r\n\r\n".utf8))?.upperBound
            let text = String(decoding: bytes, as: UTF8.self)
            let length = text.split(separator: "\r\n").first { $0.lowercased().hasPrefix("content-length:") }
                .flatMap { Int($0.dropFirst("content-length:".count).trimmingCharacters(in: .whitespaces)) } ?? 0
            if let headerEnd, bytes.count >= headerEnd + length {
                if !text.contains(" /__probe__ ") {
                    state.withLock { $0.requests.append(text) }
                }
                connection.send(content: Data(taggedResponse(text).utf8), completion: .contentProcessed { _ in connection.cancel() })
            } else if !complete && error == nil {
                receive(connection, collected: bytes)
            } else {
                connection.cancel()
            }
        }
    }
}
