import Foundation

/// The request shape every bank-sync route on an Actual server shares
/// (`/simplefin/*`, `/enablebanking/*`): a JSON POST with the sync token,
/// Actual's 60-second client timeout (loot-core `post(..., 60000)`), a capped
/// response body, and 404 / 405 / 501 read as "this server has no such route"
/// (`nil`) rather than as an error.
struct ActualServerBankSyncPost: Sendable {
    let requests: ActualServerRequestBuilder
    let session: URLSession

    /// `fileID` is sent as `X-ACTUAL-FILE-ID` when present. `limitError` is
    /// thrown when the body is larger than the cap, so each provider keeps
    /// its own copy. The body is encoded by the caller, on its own actor.
    func post(
        path: String,
        fileID: String?,
        token: String,
        jsonBody: Data,
        limitError: any Error
    ) async throws -> Data? {
        let request = try requests.makeRequest(
            path: path,
            method: "POST",
            token: token,
            fileID: fileID,
            headers: ["Accept": "application/json"],
            timeout: 60,
            body: jsonBody,
            contentType: "application/json"
        )

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await LimitedResponseReader.data(
                for: request,
                session: session,
                redirects: requests.redirectDelegate,
                maximumBytes: SimpleFINBridgeClient.maximumResponseBytes
            )
        } catch LimitedResponseReader.ReadError.limitExceeded {
            throw limitError
        } catch {
            throw ActualServerResponse.transportError(error)
        }

        let httpResponse = try ActualServerResponse.http(response, redirects: requests.redirectDelegate)
        // A server without these routes is "cannot sync", not an error.
        if [404, 405, 501].contains(httpResponse.statusCode) {
            return nil
        }
        try ActualServerResponse.requireSuccess(httpResponse, data: data)
        if let error = ActualServerResponse.structuredAPIError(from: data) { throw error }
        return data
    }
}
