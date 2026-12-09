import Foundation

/// Transport seam for the Actual server's SimpleFIN bank-sync routes.
/// Production uses `ActualServerSimpleFINClient`; tests stub this protocol.
///
/// Unsupported-route semantics: a server that does not host SimpleFIN answers
/// 404 / 405 / 501, which these methods surface as `nil` ("cannot sync"), not
/// as a thrown error. A connection failure or any other HTTP status throws —
/// an unreachable server is not the same as an unconfigured one.
///
/// `fileID` is the budget's server file ID, sent as `X-ACTUAL-FILE-ID` so a
/// server with credentials for just this budget uses them (Actual #9214).
/// Without them the server falls back to its global credentials; servers
/// that predate per-budget credentials ignore the header.
protocol SimpleFINServerTransport: Sendable {
    /// `POST /simplefin/status` → whether the server has a SimpleFIN setup
    /// token. `nil` when the routes are unsupported.
    func simpleFINStatus(fileID: String, token: String) async throws -> BankSyncServerSupport

    /// `POST /simplefin/accounts` → the SimpleFIN-side accounts the server
    /// can see. `nil` when the routes are unsupported.
    func simpleFINAccounts(fileID: String, token: String) async throws -> [SimpleFINRemoteAccount]?

    /// `POST /simplefin/transactions` → account-keyed downloads. `startDate`
    /// and `accountID` arrays are positional and must always be sent as
    /// arrays, even for a single account. `nil` when the routes are
    /// unsupported.
    func simpleFINTransactions(
        fileID: String,
        token: String,
        accountIDs: [String],
        startDates: [String]
    ) async throws -> SimpleFINTransactionsResponse?
}

/// An account on the SimpleFIN side, as returned by `/simplefin/accounts`.
/// Field names follow the server's `SyncServerSimpleFinAccount` shape; values
/// decode defensively because bridge payloads vary across server versions.
struct SimpleFINRemoteAccount: Equatable, Sendable {
    let accountID: String
    let name: String
    /// Raw decimal balance string from the bridge, preferred over the
    /// server-computed starting balance for opening-balance math.
    let balance: String?
    let currency: String?
    let institution: String?
    /// SimpleFIN organization display name; loot-core uses it as the
    /// `banks.name` half of the `(bank_id, name)` find-or-create key.
    var orgName: String?
    let orgDomain: String?
    let orgID: String?
}

/// The whole `/simplefin/transactions` response: account-keyed downloads plus
/// optional whole-request failure. Account entries may be absent or null when
/// the bridge could not answer for that account.
struct SimpleFINTransactionsResponse: Equatable, Sendable {
    let downloads: [String: BankSyncAccountDownload]
    let errorType: String?
    let errorCode: String?
    /// Where the download came from, which decides how a whole-request failure reads.
    var route: BankSyncWholeRequestFailure.Route = .server

    var hasWholeRequestError: Bool { errorCode?.isEmpty == false }

    var wholeRequestFailure: BankSyncWholeRequestFailure? {
        BankSyncWholeRequestFailure.classify(errorCode: errorCode)
    }
}

actor ActualServerSimpleFINClient: SimpleFINServerTransport {
    let baseURL: URL
    private let customHeaders: HTTPHeaderFields
    private let requests: ActualServerRequestBuilder
    private let session: URLSession

    init(baseURL: URL, customHeaders: HTTPHeaderFields = .empty, session: URLSession? = nil) {
        self.baseURL = baseURL
        self.customHeaders = customHeaders
        self.requests = ActualServerRequestBuilder(baseURL: baseURL, customHeaders: customHeaders)
        self.session = session ?? URLSession(
            configuration: ActualServerSyncClient.secureSessionConfiguration()
        )
    }

    func simpleFINStatus(fileID: String, token: String) async throws -> BankSyncServerSupport {
        guard let data = try await post(path: "/simplefin/status", fileID: fileID, token: token, body: EmptyPayload()) else {
            return .unsupported
        }
        let response = try Self.decode(SimpleFINStatusResponse.self, from: data)
        return response.configured ? .configured : .notConfigured
    }

    func simpleFINAccounts(fileID: String, token: String) async throws -> [SimpleFINRemoteAccount]? {
        guard let data = try await post(path: "/simplefin/accounts", fileID: fileID, token: token, body: EmptyPayload()) else {
            return nil
        }
        return try SimpleFINDownloadDecoder.decodeAccounts(from: data)
    }

    func simpleFINTransactions(
        fileID: String,
        token: String,
        accountIDs: [String],
        startDates: [String]
    ) async throws -> SimpleFINTransactionsResponse? {
        guard let data = try await post(
            path: "/simplefin/transactions",
            fileID: fileID,
            token: token,
            body: TransactionsRequestPayload(
                accountId: accountIDs,
                startDate: startDates
            )
        ) else {
            return nil
        }
        let response = try SimpleFINDownloadDecoder.decodeTransactionsResponse(from: data)
        let errors = [response.errorCode, response.errorType]
            + response.downloads.values.flatMap { [$0.errorCode, $0.errorType] }
        guard !errors.contains(where: customHeaders.containsCredential(in:)) else {
            throw ActualAPIError.invalidResponse
        }
        return response
    }

    // MARK: - HTTP

    private struct EmptyPayload: Encodable {}
    private struct TransactionsRequestPayload: Encodable {
        let accountId: [String]
        let startDate: [String]
    }

    /// Actual's server wraps responses in `{status: "ok", data: {...}}`;
    /// decode both that envelope and a bare `{configured}` defensively.
    private struct SimpleFINStatusResponse: Decodable {
        let configured: Bool

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            if let value = try? container.decode(Bool.self, forKey: .configured) {
                configured = value
                return
            }
            let data = try container.nestedContainer(keyedBy: CodingKeys.self, forKey: .data)
            configured = try data.decode(Bool.self, forKey: .configured)
        }

        enum CodingKeys: String, CodingKey {
            case configured
            case data
        }
    }

    private func post(path: String, fileID: String, token: String, body: some Encodable) async throws -> Data? {
        try await ActualServerBankSyncPost(requests: requests, session: session).post(
            path: path,
            fileID: fileID,
            token: token,
            jsonBody: JSONEncoder.actual.encode(body),
            limitError: SimpleFINBridgeError.responseTooLarge
        )
    }

    private static func decode<Value: Decodable>(_ type: Value.Type, from data: Data) throws -> Value {
        do {
            return try JSONDecoder.actual.decode(Value.self, from: data)
        } catch {
            throw ActualAPIError.decoding
        }
    }
}
