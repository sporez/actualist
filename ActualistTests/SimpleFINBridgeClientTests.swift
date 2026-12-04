import Foundation
import Security
import Testing
@testable import Actualist

/// Phase 5 tests (device-claim fallback): pure setup-token / access-key
/// parsing, the claim HTTP behavior, bridge response decoding, and the
/// `makeBankSyncProvider` resolution order. The suite stays serialized;
/// each test owns its own StubHTTPEndpoint.
@Suite(.serialized)
struct SimpleFINBridgeClientTests {
    private let endpoint = StubHTTPEndpoint()
    private static let accessURLBody = "https://user:secret@bridge.example/user"

    private func httpsURLString(_ value: String) -> String {
        Data(value.utf8).base64EncodedString()
    }

    // MARK: - Setup token decoding (pure)

    @Test func setupTokenDecodesToClaimURL() throws {
        let token = httpsURLString("https://bridge.example/auth/link")
        let url = try SimpleFINBridgeCredentials.claimURL(fromSetupToken: token)
        #expect(url.absoluteString == "https://bridge.example/auth/link")
    }

    @Test func setupTokenAcceptsURLSafeBase64AndMissingPadding() throws {
        // "+/" → "-_", padding stripped.
        let standard = Data("https://bridge.example/auth/??!!".utf8).base64EncodedString()
        let urlSafe = standard
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        let url = try SimpleFINBridgeCredentials.claimURL(fromSetupToken: urlSafe)
        #expect(url.absoluteString == "https://bridge.example/auth/??!!")
    }

    @Test func setupTokenRefusesJunk() {
        #expect(throws: SimpleFINBridgeError.invalidSetupToken) {
            try SimpleFINBridgeCredentials.claimURL(fromSetupToken: "not a token")
        }
    }

    @Test func setupTokenRefusesNonHTTPS() {
        #expect(throws: SimpleFINBridgeError.insecureURL) {
            try SimpleFINBridgeCredentials.claimURL(fromSetupToken: httpsURLString("http://bridge.example/auth/link"))
        }
    }

    // MARK: - Access-key parsing (pure, hand-rolled)

    @Test func accessKeyParsesAtSignInPassword() throws {
        let credentials = try SimpleFINBridgeCredentials.accessCredentials(
            fromClaimBody: "https://user:p@ss@bridge.example/user"
        )
        #expect(credentials.username == "user")
        #expect(credentials.password == "p@ss")
    }

    @Test func accessKeyParsesColonInPassword() throws {
        let credentials = try SimpleFINBridgeCredentials.accessCredentials(
            fromClaimBody: "https://user:a:b:c@bridge.example/user"
        )
        #expect(credentials.username == "user")
        #expect(credentials.password == "a:b:c")
    }

    @Test func accessKeyRefusesNonHTTPSBody() {
        #expect(throws: SimpleFINBridgeError.insecureURL) {
            try SimpleFINBridgeCredentials.accessCredentials(
                fromClaimBody: "http://user:pass@bridge.example/user"
            )
        }
    }

    @Test func accessKeyRefusesMissingCredentialParts() {
        #expect(throws: SimpleFINBridgeError.invalidAccessURL) {
            try SimpleFINBridgeCredentials.accessCredentials(
                fromClaimBody: "https://bridge.example/user"
            )
        }
        #expect(throws: SimpleFINBridgeError.invalidAccessURL) {
            try SimpleFINBridgeCredentials.accessCredentials(
                fromClaimBody: "https://noseparator@bridge.example/user"
            )
        }
    }

    @Test func baseURLStripsCredentials() throws {
        let url = try SimpleFINBridgeCredentials.baseURL(fromClaimBody: Self.accessURLBody)
        #expect(url.absoluteString == "https://bridge.example/user")
    }

    @Test func basicAuthorizationEncodesUserAndPassword() {
        let header = SimpleFINBridgeCredentials.basicAuthorization(username: "user", password: "p@ss:word")
        #expect(header == "Basic \(Data("user:p@ss:word".utf8).base64EncodedString())")
    }

    // MARK: - Claim (network)

    private func makeClaimClient(statusCode: Int, body: String) -> URLSession {
        endpoint.respond(statusCode: statusCode, body: body)
        return endpoint.makeSession()
    }

    @Test func claimReturnsParsedCredentialsAndBaseURL() async throws {
        let session = makeClaimClient(statusCode: 200, body: Self.accessURLBody)
        let claimed = try await SimpleFINBridgeClient.claim(
            setupToken: httpsURLString("https://bridge.example/auth/link"),
            session: session
        )
        #expect(claimed.baseURL.absoluteString == "https://bridge.example/user")
        #expect(claimed.username == "user")
        #expect(claimed.password == "secret")
    }

    @Test func claim403MeansAlreadyClaimed() async throws {
        let session = makeClaimClient(statusCode: 403, body: "")
        await #expect(throws: SimpleFINBridgeError.alreadyClaimed) {
            try await SimpleFINBridgeClient.claim(
                setupToken: httpsURLString("https://bridge.example/auth/link"),
                session: session
            )
        }
    }

    @Test func claim200WithForbiddenBodyMeansAlreadyClaimed() async throws {
        let session = makeClaimClient(statusCode: 200, body: "Forbidden")
        await #expect(throws: SimpleFINBridgeError.alreadyClaimed) {
            try await SimpleFINBridgeClient.claim(
                setupToken: httpsURLString("https://bridge.example/auth/link"),
                session: session
            )
        }
    }

    @Test func claim500SurfacesUnexpectedStatus() async throws {
        let session = makeClaimClient(statusCode: 500, body: "boom")
        await #expect(throws: SimpleFINBridgeError.unexpectedStatus(500)) {
            try await SimpleFINBridgeClient.claim(
                setupToken: httpsURLString("https://bridge.example/auth/link"),
                session: session
            )
        }
    }

    // MARK: - Bridge response decoding (network)

    private func makeBridgeClient(body: String) -> SimpleFINBridgeClient {
        endpoint.respond(statusCode: 200, body: body)
        return SimpleFINBridgeClient(
            baseURL: URL(string: "https://bridge.example/user")!,
            username: "user",
            password: "secret",
            session: endpoint.makeSession()
        )
    }

    @Test func remoteAccountsDecodeBalanceAndOrg() async throws {
        let client = makeBridgeClient(body: """
        {"errors": [], "errlist": [{"code": "notice", "msg": "Provider notice", "account_id": "acct_1"}], "accounts": [{
            "id": "acct_1",
            "name": "Checking",
            "balance": "1234.56",
            "currency": "USD",
            "institution": "First Bank",
            "org": {"domain": "firstbank.example", "id": "org_9", "name": "First Bank"}
        }]}
        """)
        let accounts = try await client.remoteAccounts()
        #expect(accounts.count == 1)
        #expect(accounts.first?.accountID == "acct_1")
        #expect(accounts.first?.balance == "1234.56")
        #expect(accounts.first?.orgName == "First Bank")
        #expect(accounts.first?.orgDomain == "firstbank.example")
        #expect(accounts.first?.orgID == "org_9")
        let query = try #require(endpoint.lastRequest?.url?.query)
        #expect(query.contains("balances-only=1"))
        #expect(!query.contains("pending=1"))
    }

    /// One bridge account as the spec shapes it, with the fields Actual's server reads.
    private static func bridgeAccount(_ id: String, transactions: String) -> String {
        """
        {"id": "\(id)", "name": "\(id)", "currency": "USD", "balance": "50.00", "balance-date": 1709337600,
         "org": {"name": "First Bank", "id": "org_9"}, "transactions": [\(transactions)]}
        """
    }

    private static func bridgeAnswer(_ accounts: [String]) -> String {
        #"{"errors": [], "accounts": [\#(accounts.joined(separator: ","))]}"#
    }

    @Test func downloadIsWhatTheActualServerWouldSend() async throws {
        let client = makeBridgeClient(body: Self.bridgeAnswer([Self.bridgeAccount("acct_1", transactions: """
            {"id": "tx_1", "posted": 1709253000, "amount": "-12.50", "description": "Coffee", "payee": "Cafe",
             "extra": {"notes": "morning"}},
            {"id": "tx_2", "posted": 0, "transacted_at": 1709339400, "amount": "-3.25", "description": "Gas",
             "payee": "Station", "pending": true}
            """)]))
        let response = try await client.transactions(accountIDs: ["acct_1"], startDates: ["2024-02-01"])
        #expect(response.route == .device)
        let download = try #require(response.downloads["acct_1"])
        #expect(download.errorCode == nil)
        #expect(download.transactions.map(\.id) == ["tx_2", "tx_1"])
        #expect(download.transactions.map(\.notes) == ["Gas", "Coffee"])
        #expect(download.transactions.map(\.payeeName) == ["Station", "Cafe"])
        #expect(download.transactions.map(\.booked) == [false, true])
        #expect(download.transactions.map(\.currency) == ["USD", "USD"])
        #expect(download.transactions.last?.rawFields["postedDate"]?.scalarString == "2024-03-01")
        #expect(download.transactions.last?.rawFields["description"] == nil)
        #expect(download.currentBalance == BankSyncDecimalBalance(amount: "50.00", currency: "USD"))
        #expect(download.startingBalance == 5000)
    }

    @Test func batchedTransactionsUseEarliestRequestDateAndFilterEachAccountWindow() async throws {
        let client = makeBridgeClient(body: Self.bridgeAnswer([
            Self.bridgeAccount("older-window", transactions: """
                {"id": "old-jan", "posted": 1705320000, "amount": "-1.00", "description": "January", "payee": "A"}
                """),
            Self.bridgeAccount("newer-window", transactions: """
                {"id": "new-jan", "posted": 1705320000, "amount": "-2.00", "description": "Too old", "payee": "B"},
                {"id": "new-mar", "posted": 1709294400, "amount": "-3.00", "description": "March", "payee": "C"}
                """),
        ]))

        let response = try await client.transactions(
            accountIDs: ["older-window", "newer-window"],
            startDates: ["2024-01-01", "2024-02-01"]
        )

        #expect(response.downloads["older-window"]?.transactions.map(\.id) == ["old-jan"])
        #expect(response.downloads["newer-window"]?.transactions.map(\.id) == ["new-mar"])
        let query = try #require(endpoint.lastRequest?.url?.query)
        // 2024-01-01T00:00:00Z, the earliest start date.
        #expect(query.contains("start-date=1704067200"))
        #expect(query.contains("account=older-window&account=newer-window"))
    }

    @Test func transactionsRequestSendsBasicAuthAndDateQuery() async throws {
        let client = makeBridgeClient(body: #"{"errors": [], "accounts": []}"#)
        _ = try await client.transactions(accountIDs: ["acct_1"], startDates: ["2024-02-01"])
        let request = try #require(endpoint.lastRequest)
        #expect(request.url?.path.hasSuffix("/accounts") == true)
        let query = request.url?.query ?? ""
        #expect(query.contains("start-date="))
        #expect(query.contains("end-date="))
        #expect(query.contains("pending=1"))
        #expect(query.contains("account=acct_1"))
        #expect(request.value(forHTTPHeaderField: "Authorization")?
            .hasPrefix("Basic ") == true)
    }

    /// Actual's server writes its bridge request with `URLSearchParams`, so a `+` or a space in an
    /// account ID reaches the bridge as itself.
    @Test func accountIDsAreFormEncodedAsTheServerSendsThem() async throws {
        let client = makeBridgeClient(body: #"{"errors": [], "accounts": []}"#)
        _ = try await client.transactions(accountIDs: ["a+b c&d"], startDates: ["2024-02-01"])
        let url = try #require(endpoint.lastRequest?.url)
        #expect(URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedQuery?
            .hasSuffix("account=a%2Bb+c%26d") == true)
    }

    /// A broken bridge must not be able to overflow the stack.
    @Test func aDeeplyNestedAnswerIsUnreadable() async throws {
        let deep = String(repeating: "[", count: 200_000) + String(repeating: "]", count: 200_000)
        let client = makeBridgeClient(body: #"{"errors": [], "accounts": "# + deep + "}")
        let response = try await client.transactions(accountIDs: ["acct_1"], startDates: ["2024-02-01"])
        #expect(response.errorCode == "SERVER_DOWN")
    }

    @Test func missingAccountBecomesAccountMissingDownload() async throws {
        let client = makeBridgeClient(body: #"{"errors": [], "accounts": []}"#)
        let response = try await client.transactions(accountIDs: ["gone"], startDates: ["2024-02-01"])
        #expect(response.downloads["gone"]?.errorCode == "ACCOUNT_MISSING")
    }

    @Test func refusedKeyAndLapsedPaymentAnswerWithActualsCodes() async throws {
        let client = makeBridgeClient(body: "")
        endpoint.respond(statusCode: 403, body: "Forbidden")
        let revoked = try await client.transactions(accountIDs: ["acct_1"], startDates: ["2024-02-01"])
        #expect(revoked.errorCode == "INVALID_ACCESS_TOKEN")
        #expect(revoked.wholeRequestFailure == .accessRejected)
        await #expect(throws: SimpleFINBridgeError.accessRevoked) {
            _ = try await client.remoteAccounts()
        }

        endpoint.respond(statusCode: 402, body: "Payment Required")
        let lapsed = try await client.transactions(accountIDs: ["acct_1"], startDates: ["2024-02-01"])
        #expect(lapsed.errorCode == "SERVER_DOWN")
        #expect(lapsed.route == .device)
        await #expect(throws: SimpleFINBridgeError.unexpectedStatus(402)) {
            _ = try await client.remoteAccounts()
        }
    }

    // MARK: - Unreachable bridge

    @Test func silentBridgeFailsNamingSimpleFINBridge() async throws {
        let client = makeBridgeClient(body: "")
        endpoint.fail(with: .timedOut)
        let error = try await #require(throws: SimpleFINBridgeError.self) {
            _ = try await client.remoteAccounts()
        }
        #expect(error == .unreachable(.timedOut))
        let message = try #require(error.userFacingMessage)
        #expect(message.contains("SimpleFIN Bridge"))
        #expect(!message.contains("Actual server"))
    }

    @Test func transactionsAndClaimFailNamingSimpleFINBridge() async throws {
        let client = makeBridgeClient(body: "")
        endpoint.fail(with: .cannotConnectToHost)
        await #expect(throws: SimpleFINBridgeError.unreachable(.cannotConnectToHost)) {
            _ = try await client.transactions(accountIDs: ["acct_1"], startDates: ["2024-02-01"])
        }
        await #expect(throws: SimpleFINBridgeError.unreachable(.cannotConnectToHost)) {
            try await SimpleFINBridgeClient.claim(
                setupToken: httpsURLString("https://bridge.example/auth/link"),
                session: endpoint.makeSession()
            )
        }
        #expect(SimpleFINBridgeError.unreachable(.cannotConnectToHost).userFacingMessage
            == "Actualist could not reach SimpleFIN Bridge.")
        #expect(SimpleFINBridgeError.unreachable(.notConnectedToInternet).userFacingMessage
            == "This device is not connected to a network.")
    }

    @Test func cancelledBridgeRequestStaysCancellation() async {
        let client = makeBridgeClient(body: "")
        endpoint.fail(with: .cancelled)
        await #expect(throws: CancellationError.self) {
            _ = try await client.remoteAccounts()
        }
    }

    // MARK: - Redirects (Actual's `getAccounts` follows them by hand, hop by hop)

    private func redirectingClient(_ answers: [StubHTTPEndpoint.Answer]) -> SimpleFINBridgeClient {
        endpoint.respond(sequence: answers)
        return SimpleFINBridgeClient(
            baseURL: URL(string: "https://bridge.example/user")!,
            username: "user",
            password: "secret",
            session: endpoint.makeSession()
        )
    }

    private static let emptyAccounts = StubHTTPEndpoint.Answer(statusCode: 200, body: #"{"errors": [], "accounts": []}"#)

    @Test(arguments: [
        "ftp://mirror.example/accounts", "file:///etc/passwd", "https://user:pass@mirror.example/accounts",
        "https://", "javascript:void(0)",
    ])
    func redirectToAnUnusableAddressIsRefusedBeforeAnyRequest(location: String) async throws {
        // Actual's `assertUrlAllowed` refuses a scheme other than http or https for every hop.
        let client = redirectingClient([.init(statusCode: 302, location: location), Self.emptyAccounts])
        await #expect(throws: SimpleFINBridgeError.redirectRefused) {
            _ = try await client.remoteAccounts()
        }
        #expect(endpoint.requests.count == 1)
    }

    @Test func redirectWithinTheOriginKeepsTheSignInAndResolvesRelativeAddresses() async throws {
        let client = redirectingClient([
            .init(statusCode: 301, location: "/other/accounts"),
            .init(statusCode: 307, location: "https://bridge.example:443/third?balances-only=1"),
            Self.emptyAccounts,
        ])
        _ = try await client.remoteAccounts()
        let requests = endpoint.requests
        #expect(requests.map { $0.url?.path } == ["/user/accounts", "/other/accounts", "/third"])
        #expect(requests.map { $0.httpMethod } == ["GET", "GET", "GET"])
        #expect(requests.allSatisfy { $0.value(forHTTPHeaderField: "Authorization")?.hasPrefix("Basic ") == true })
    }

    @Test(arguments: [
        "https://mirror.example/accounts", "http://bridge.example/accounts", "https://bridge.example:8443/accounts",
    ])
    func redirectToAnotherOriginDropsTheSignInForGood(location: String) async throws {
        // A different host, scheme or port is another origin; coming back does not restore it.
        let client = redirectingClient([
            .init(statusCode: 302, location: location),
            .init(statusCode: 302, location: "https://bridge.example/user/accounts"),
            Self.emptyAccounts,
        ])
        _ = try await client.remoteAccounts()
        #expect(endpoint.requests.map { $0.value(forHTTPHeaderField: "Authorization") != nil } == [true, false, false])
    }

    @Test func redirectWithoutALocationIsTheFinalAnswer() async throws {
        for location in [nil, ""] as [String?] {
            let client = redirectingClient([.init(statusCode: 302, location: location)])
            await #expect(throws: SimpleFINBridgeError.unexpectedStatus(302)) {
                _ = try await client.remoteAccounts()
            }
            #expect(endpoint.requests.count == 1)
        }
    }

    @Test func sixthRedirectFailsButFiveFollow() async throws {
        let hops = (1...6).map { StubHTTPEndpoint.Answer(statusCode: 302, location: "/hop-\($0)") }
        let five = redirectingClient(Array(hops.prefix(5)) + [Self.emptyAccounts])
        _ = try await five.remoteAccounts()
        #expect(endpoint.requests.count == 6)

        let six = redirectingClient(hops + [Self.emptyAccounts])
        await #expect(throws: SimpleFINBridgeError.tooManyRedirects) {
            _ = try await six.remoteAccounts()
        }
        #expect(endpoint.requests.count == 6)
        #expect(SimpleFINBridgeError.tooManyRedirects.userFacingMessage?.contains("SimpleFIN Bridge") == true)
        #expect(SimpleFINBridgeError.redirectRefused.userFacingMessage?.contains("SimpleFIN Bridge") == true)
    }

    /// Actual's claim uses `redirect: 'manual'`, so a redirect fails the claim.
    @Test(arguments: [301, 302, 307])
    func claimDoesNotFollowARedirect(status: Int) async throws {
        endpoint.respond(sequence: [.init(statusCode: status, location: "https://mirror.example/claim"), .init(statusCode: 200, body: Self.accessURLBody)])
        await #expect(throws: SimpleFINBridgeError.unexpectedStatus(status)) {
            try await SimpleFINBridgeClient.claim(
                setupToken: httpsURLString("https://bridge.example/auth/link"),
                session: endpoint.makeSession()
            )
        }
        #expect(endpoint.requests.count == 1)
    }

    private static func makeChunkedSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ChunkedStubURLProtocol.self]
        return URLSession(configuration: configuration)
    }

    @Test func oversizedSimpleFINBridgeReplyThrowsBankSyncCopy() async throws {
        let host = "bridge-\(UUID().uuidString.lowercased()).example"
        let cap = SimpleFINBridgeClient.maximumResponseBytes
        ChunkedStubURLProtocol.register(
            host: host,
            script: .init(chunkSize: 1_024 * 1_024, chunkCount: cap / (1_024 * 1_024) + 1, declaresLength: false)
        )
        let session = Self.makeChunkedSession()
        defer { session.invalidateAndCancel() }
        let client = SimpleFINBridgeClient(
            baseURL: URL(string: "https://\(host)/user")!,
            username: "user",
            password: "secret",
            session: session
        )

        await #expect(throws: SimpleFINBridgeError.responseTooLarge) {
            _ = try await client.remoteAccounts()
        }
        #expect(
            SimpleFINBridgeError.responseTooLarge.errorDescription
                == "SimpleFIN sent more data than Actualist can handle, so nothing was imported."
        )
    }
}

// MARK: - Provider resolution (store-level)

/// `makeBankSyncProvider` ordering: server configured wins; unreachable
/// server + device key falls back to the bridge; no key rethrows.
extension LocalFirstActualStoreTests {
    private func saveDeviceKey(_ bundle: OpenedWritableStoreBundle) throws {
        try bundle.keychain.saveSimpleFINAccessURL("https://user:secret@bridge.example/user")
    }

    @Test func serverConfiguredWinsOverStoredDeviceKey() async throws {
        let bundle = try await makeBankSyncStore(
            transport: StubSimpleFINTransport(support: .configured)
        )
        try saveDeviceKey(bundle)
        let provider = try await bundle.store.simpleFIN.provider(budgetID: "group-1")
        #expect(!provider.isDevice)
    }

    @Test func serverWithoutSimpleFINUsesDeviceKey() async throws {
        let bundle = try await makeBankSyncStore(
            transport: StubSimpleFINTransport(support: .notConfigured)
        )
        try saveDeviceKey(bundle)
        let provider = try await bundle.store.simpleFIN.provider(budgetID: "group-1")
        #expect(provider.isDevice)
    }

    @Test func serverWithoutSimpleFINAndNoDeviceKeyRefusesLocally() async throws {
        let bundle = try await makeBankSyncStore(
            transport: StubSimpleFINTransport(support: .unsupported)
        )
        await #expect(throws: BankSyncWorkflows.BankSyncStoreError.notConfigured) {
            try await bundle.store.simpleFIN.provider(budgetID: "group-1")
        }
    }

    @Test func unreachableServerWithDeviceKeyFallsBackToBridge() async throws {
        let bundle = try await makeBankSyncStore(
            transport: StubSimpleFINTransport(failure: ActualAPIError.transport(URLError.Code.cannotFindHost))
        )
        try saveDeviceKey(bundle)
        let provider = try await bundle.store.simpleFIN.provider(budgetID: "group-1")
        #expect(provider.isDevice)
    }

    @Test func aServerThatCannotBeReachedUsesTheDeviceKey() async throws {
        let failures: [ActualAPIError] = [
            .localNetworkDenied, .httpStatus(502), .httpStatus(503), .httpStatus(504),
            .serverRejected(status: 503, reason: .unknown),
        ]
        for failure in failures {
            let bundle = try await makeBankSyncStore(transport: StubSimpleFINTransport(failure: failure))
            try saveDeviceKey(bundle)
            let provider = try? await bundle.store.simpleFIN.provider(budgetID: "group-1")
            #expect(provider?.isDevice == true, "\(failure)")
        }
    }

    @Test func aServerThatAnswersWithAnErrorDoesNotUseTheDeviceKey() async throws {
        let failures: [ActualAPIError] = [
            .httpStatus(401), .httpStatus(403), .httpStatus(500), .serverRejected(status: 500, reason: .unknown),
            .decoding, .invalidResponse,
        ]
        for failure in failures {
            let bundle = try await makeBankSyncStore(transport: StubSimpleFINTransport(failure: failure))
            try saveDeviceKey(bundle)
            await #expect(throws: ActualAPIError.self, "\(failure)") {
                _ = try await bundle.store.simpleFIN.provider(budgetID: "group-1")
            }
        }
    }

    @Test func anUnreachablePrimaryUsesTheFallbackServerBeforeTheDeviceKey() async throws {
        let primary = StubSimpleFINTransport(failure: .transport(.cannotConnectToHost))
        let fallback = StubSimpleFINTransport()
        let bundle = try await makeOpenedWritableStoreBundle(
            simpleFINTransportFactory: { url in url.host == "sync.example" ? primary : fallback },
            additionalFixtureSQL: Self.bankSyncColumnsSQL
        )
        bundle.store.openedServerURLString = "https://sync.example"
        bundle.store.fallbackServerURLString = "https://fallback.example.com"
        try bundle.keychain.saveActualSyncToken("test-sync-token")
        try saveDeviceKey(bundle)

        // The screen's probe and the provider take the same route.
        #expect(try await bundle.store.simpleFIN.support(budgetID: "group-1") == .configured)
        let provider = try await bundle.store.simpleFIN.provider(budgetID: "group-1")
        #expect(!provider.isDevice)
        _ = try await provider.transactions(accountIDs: ["sfin-1"], startDates: ["2026-06-01"])
        #expect(await fallback.transactionsRequests.count == 1)
        #expect(await primary.transactionsRequests.isEmpty)
    }

    @Test func unreachableServerWithoutDeviceKeyThrows() async throws {
        let bundle = try await makeBankSyncStore(
            transport: StubSimpleFINTransport(failure: ActualAPIError.transport(URLError.Code.cannotFindHost))
        )
        await #expect(throws: ActualAPIError.self) {
            try await bundle.store.simpleFIN.provider(budgetID: "group-1")
        }
    }

    @Test func unavailableDeviceKeyDoesNotBecomeUnconfiguredOrPersistProviderFailure() async throws {
        let backend = FakeKeychainBackend()
        let bundle = try await makeBankSyncStore(
            transport: StubSimpleFINTransport(support: .notConfigured), keychainBackend: backend
        )
        try saveDeviceKey(bundle)
        backend.copyFailureAccountStatuses[bundle.keychain.simplefinAccessKeyAccount] = errSecAuthFailed
        #expect(throws: KeychainReadError.unavailable(errSecAuthFailed)) {
            try bundle.store.simpleFIN.hasDeviceKey()
        }
        await #expect(throws: KeychainReadError.unavailable(errSecAuthFailed)) {
            try await bundle.store.simpleFIN.provider(budgetID: "group-1")
        }
        let rows = try await bundle.store.bankSync.bankSyncAccountRows(budgetID: "group-1")
        #expect(rows.allSatisfy { $0.durableStatus == nil })
        backend.copyFailureAccountStatuses = [:]
        #expect(try bundle.store.simpleFIN.hasDeviceKey())
        #expect(try await bundle.store.simpleFIN.provider(budgetID: "group-1").isDevice)
    }

    @Test func transportFailureDoesNotMaskUnavailableDeviceKeyAsOffline() async throws {
        let backend = FakeKeychainBackend()
        let bundle = try await makeBankSyncStore(
            transport: StubSimpleFINTransport(failure: .transport(.cannotFindHost)), keychainBackend: backend
        )
        try saveDeviceKey(bundle)
        backend.copyFailureAccountStatuses[bundle.keychain.simplefinAccessKeyAccount] = errSecInteractionNotAllowed
        await #expect(throws: KeychainReadError.unavailable(errSecInteractionNotAllowed)) {
            try await bundle.store.simpleFIN.provider(budgetID: "group-1")
        }
    }

    @Test func forgetRemovesDeviceKeyOnlyAndKeysSurviveBudgetSwitch() async throws {
        let bundle = try await makeBankSyncStore(
            transport: StubSimpleFINTransport(support: .notConfigured)
        )
        try saveDeviceKey(bundle)
        #expect(try bundle.store.simpleFIN.hasDeviceKey())
        // Erase must wipe the device key with the rest of local data.
        #expect(try bundle.store.keychain.readSimpleFINAccessURL() != nil)
        try bundle.store.simpleFIN.forgetDeviceKey()
        #expect(try !bundle.store.simpleFIN.hasDeviceKey())
        #expect(try bundle.store.keychain.readSimpleFINAccessURL() == nil)
    }
}
