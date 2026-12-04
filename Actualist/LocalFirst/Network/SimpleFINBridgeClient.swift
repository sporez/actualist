import Foundation

/// Direct SimpleFIN bridge client: the Actual server's SimpleFIN routes with the server left out.
/// Used when the Actual server does not host SimpleFIN and the user claimed a setup token on this
/// device. It fetches `GET {access base}/accounts` with HTTP Basic auth and hands the bridge's
/// answer to `SimpleFINServerConversion`, which answers as Actual's server would, so both setups
/// decode, review and import the same download.
actor SimpleFINBridgeClient {
    /// Base URL without credentials (e.g. `https://bridge.example/user`).
    let baseURL: URL
    private let username: String
    private let password: String
    private let session: URLSession
    private let now: @Sendable () -> Date

    /// Largest `/accounts` reply read. A heavy user's 90-day history for a few
    /// hundred accounts is a few MiB of JSON; 16 MiB leaves ample headroom while
    /// still bounding a hostile or broken bridge.
    static let maximumResponseBytes = 16 * 1_024 * 1_024

    init(
        baseURL: URL,
        username: String,
        password: String,
        session: URLSession? = nil,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.baseURL = baseURL
        self.username = username
        self.password = password
        self.session = session ?? URLSession(
            configuration: ActualServerSyncClient.secureSessionConfiguration()
        )
        self.now = now
    }

    /// A claim reply is one access URL; 64 KiB is far above any real one.
    private static let maximumClaimResponseBytes = 64 * 1_024

    /// One-time claim of a setup token. HTTP 403 and a 200 body starting
    /// `Forbidden` both mean the token was already claimed.
    static func claim(
        setupToken: String,
        session: URLSession? = nil
    ) async throws -> (baseURL: URL, username: String, password: String) {
        let claimURL = try SimpleFINBridgeCredentials.claimURL(fromSetupToken: setupToken)
        var request = URLRequest(url: claimURL)
        request.httpMethod = "POST"
        request.timeoutInterval = 60
        request.setValue("0", forHTTPHeaderField: "Content-Length")

        let usedSession = session ?? URLSession(
            configuration: ActualServerSyncClient.secureSessionConfiguration()
        )
        let data: Data
        let response: URLResponse
        do {
            // Actual's claim uses `redirect: 'manual'`, so a 3xx answer fails the claim.
            (data, response) = try await LimitedResponseReader.data(
                for: request,
                session: usedSession,
                followsRedirects: false,
                maximumBytes: maximumClaimResponseBytes
            )
        } catch LimitedResponseReader.ReadError.limitExceeded {
            throw SimpleFINBridgeError.responseTooLarge
        } catch {
            throw Self.bridgeTransportError(error)
        }
        guard let httpResponse = response as? HTTPURLResponse else {
            throw SimpleFINBridgeError.invalidResponse
        }
        if httpResponse.statusCode == 403 {
            throw SimpleFINBridgeError.alreadyClaimed
        }
        guard httpResponse.statusCode == 200 else {
            throw SimpleFINBridgeError.unexpectedStatus(httpResponse.statusCode)
        }
        // Some bridges answer 200 with a plain-text rejection.
        let body = String(data: data, encoding: .utf8) ?? ""
        if body.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .hasPrefix("forbidden") {
            throw SimpleFINBridgeError.alreadyClaimed
        }
        let credentials = try SimpleFINBridgeCredentials.accessCredentials(fromClaimBody: body)
        let baseURL = try SimpleFINBridgeCredentials.baseURL(fromClaimBody: body)
        return (baseURL, credentials.username, credentials.password)
    }

    /// All SimpleFIN-side accounts with their current balances, read the way Actual's server reads
    /// them (`SimpleFINServerConversion`, then `SimpleFINDownloadDecoder`). An answer Actual's
    /// route reports as an error fails here too, worded for the device.
    func remoteAccounts() async throws -> [SimpleFINRemoteAccount] {
        let answer = try await fetch(query: SimpleFINServerConversion.accountsQuery)
        let data = SimpleFINServerConversion.accountsData(answer)
        if case .object(let fields) = data, fields["error_code"] != nil {
            switch answer.statusCode {
            case 200: throw SimpleFINBridgeError.invalidResponse
            case 403: throw SimpleFINBridgeError.accessRevoked
            default: throw SimpleFINBridgeError.unexpectedStatus(answer.statusCode)
            }
        }
        return try SimpleFINDownloadDecoder.decodeAccounts(from: Self.envelope(data))
    }

    /// Account-keyed downloads for the requested accounts, exactly what Actual's server would
    /// answer for the bridge's answer, so the shared decoder, review and apply pipeline cannot tell
    /// the two setups apart. `accountIDs` and `startDates` are positional.
    func transactions(
        accountIDs: [String],
        startDates: [String]
    ) async throws -> SimpleFINTransactionsResponse {
        guard accountIDs.count == startDates.count else {
            throw ActualAPIError.invalidResponse
        }
        let accounts = zip(accountIDs, startDates).map {
            SimpleFINServerConversion.RequestedAccount(id: $0, startDate: $1)
        }
        let data: BankSyncRawValue
        switch SimpleFINServerConversion.transactionsRequest(accounts, now: now()) {
        case .answer(let answer):
            data = answer
        case .askBridge(let query):
            data = SimpleFINServerConversion.transactionsData(try await fetch(query: query), accounts: accounts)
        }
        var response = try SimpleFINDownloadDecoder.decodeTransactionsResponse(from: Self.envelope(data))
        response.route = .device
        return response
    }

    /// A failed transfer, classified as for an Actual server (`ActualServerResponse.transportError`)
    /// and worded for the bridge, so the message names SimpleFIN Bridge and not the user's server.
    private static func bridgeTransportError(_ error: any Error) -> any Error {
        let classified = ActualServerResponse.transportError(error)
        if case ActualAPIError.transport(let code) = classified {
            return SimpleFINBridgeError.unreachable(code)
        }
        return classified
    }

    // MARK: - Requests

    private func accountsRequest(query: [URLQueryItem]) throws -> URLRequest {
        var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)
        let basePath = components?.path.trimmingCharacters(in: CharacterSet(charactersIn: "/")) ?? ""
        components?.path = "/" + [basePath, "accounts"].joined(separator: "/")
        // Form encoding, as the server writes its bridge request: `+` in an account ID stays a `+`.
        components?.percentEncodedQuery = Self.formEncoded(query)
        guard let url = components?.url else {
            throw SimpleFINBridgeError.invalidAccessURL
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 60
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(
            SimpleFINBridgeCredentials.basicAuthorization(username: username, password: password),
            forHTTPHeaderField: "Authorization"
        )
        return request
    }

    /// `URLSearchParams.toString()`: letters, digits and `*-._` as they are, a space as `+`,
    /// every other byte as `%XX`.
    private static func formEncoded(_ query: [URLQueryItem]) -> String {
        func encode(_ text: String) -> String {
            text.utf8.map { byte -> String in
                switch byte {
                case UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "A")...UInt8(ascii: "Z"),
                     UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: "*"), UInt8(ascii: "-"),
                     UInt8(ascii: "."), UInt8(ascii: "_"):
                    String(UnicodeScalar(byte))
                case UInt8(ascii: " "):
                    "+"
                default:
                    String(format: "%%%02X", byte)
                }
            }.joined()
        }
        return query.map { "\(encode($0.name))=\(encode($0.value ?? ""))" }.joined(separator: "&")
    }

    /// Actual's server follows at most this many redirects (`MAX_REDIRECTS` in `app-simplefin.js`).
    static let maximumRedirects = 5

    /// The account-list request, following redirects one hop at a time as Actual's server does
    /// (`getAccounts`): a 3xx answer with a `Location` goes to that address, resolved against the
    /// current one; a sixth redirect fails; a hop to another origin (scheme, host or port) sends no
    /// sign-in from then on, even on a later hop back to the first origin.
    private func fetch(query: [URLQueryItem]) async throws -> SimpleFINServerConversion.BridgeAnswer {
        var request = try accountsRequest(query: query)
        var redirectsFollowed = 0
        while true {
            let (data, response) = try await send(request)
            guard let location = Self.redirectLocation(of: response) else {
                return SimpleFINServerConversion.BridgeAnswer(statusCode: response.statusCode, body: data)
            }
            guard redirectsFollowed < Self.maximumRedirects else {
                throw SimpleFINBridgeError.tooManyRedirects
            }
            request = try Self.redirected(request, to: location)
            redirectsFollowed += 1
        }
    }

    private func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await LimitedResponseReader.data(
                for: request,
                session: session,
                followsRedirects: false,
                maximumBytes: Self.maximumResponseBytes
            )
        } catch LimitedResponseReader.ReadError.limitExceeded {
            throw SimpleFINBridgeError.responseTooLarge
        } catch {
            throw Self.bridgeTransportError(error)
        }
        guard let httpResponse = response as? HTTPURLResponse else {
            throw SimpleFINBridgeError.invalidResponse
        }
        return (data, httpResponse)
    }

    /// The `Location` of a redirect, as Actual reads it: any 3xx status with a non-empty header.
    /// Any other answer, a 3xx with no `Location` included, is the final one.
    private static func redirectLocation(of response: HTTPURLResponse) -> String? {
        guard (300..<400).contains(response.statusCode),
              let location = response.value(forHTTPHeaderField: "Location"), !location.isEmpty else { return nil }
        return location
    }

    /// The request for the next hop: a GET for `location` resolved against the current address, which
    /// must be an http(s) URL without credentials (Actual's `assertUrlAllowed` refuses other
    /// schemes). `Authorization` is removed for good once the origin changes.
    private static func redirected(_ request: URLRequest, to location: String) throws -> URLRequest {
        guard let current = request.url,
              let next = URL(string: location, relativeTo: current)?.absoluteURL,
              let currentOrigin = try? HTTPOrigin(url: current),
              let nextOrigin = try? HTTPOrigin(url: next) else {
            throw SimpleFINBridgeError.redirectRefused
        }
        var followed = request
        followed.url = next
        if nextOrigin != currentOrigin {
            followed.setValue(nil, forHTTPHeaderField: "Authorization")
        }
        return followed
    }

    /// The `{status, data}` envelope Actual's server wraps every answer in.
    private static func envelope(_ data: BankSyncRawValue) throws -> Data {
        try JSONEncoder().encode(["status": BankSyncRawValue.string("ok"), "data": data])
    }
}
