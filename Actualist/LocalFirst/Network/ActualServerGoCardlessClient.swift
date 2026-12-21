import Foundation

protocol GoCardlessServerTransport: Sendable {
    func removeAccount(requisitionID: String?, token: String) async throws
}

actor ActualServerGoCardlessClient: GoCardlessServerTransport {
    private let poster: ActualServerBankSyncPost

    init(baseURL: URL, customHeaders: HTTPHeaderFields = .empty, session: URLSession? = nil) {
        poster = ActualServerBankSyncPost(
            requests: ActualServerRequestBuilder(baseURL: baseURL, customHeaders: customHeaders),
            session: session ?? URLSession(configuration: ActualServerSyncClient.secureSessionConfiguration())
        )
    }

    func removeAccount(requisitionID: String?, token: String) async throws {
        struct Response: Decodable { let status: String }

        guard let data = try await poster.post(
            path: "/gocardless/remove-account",
            fileID: nil,
            token: token,
            jsonBody: JSONEncoder.actual.encode(["requisitionId": requisitionID]),
            limitError: ActualAPIError.invalidResponse
        ), try JSONDecoder.actual.decode(Response.self, from: data).status == "ok" else {
            throw ActualAPIError.invalidResponse
        }
    }
}
