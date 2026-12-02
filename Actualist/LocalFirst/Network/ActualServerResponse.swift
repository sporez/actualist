import Foundation

/// How every Actual server client reads the outcome of one request: a failed
/// transfer becomes `ActualAPIError.transport` (or stays cancellation), a
/// response must be HTTP and not a refused redirect, and a status outside 2xx
/// becomes the server's own error. Each client still states its response cap,
/// what it throws when the cap is hit, and any status it reads as "no such
/// route".
enum ActualServerResponse {
    /// The error a failed transfer throws. Cancellation stays cancellation;
    /// the app's own errors (a refused redirect, a size limit the caller
    /// mapped) pass through; a URL failure keeps its code.
    static func transportError(_ error: any Error) -> any Error {
        if error.isCancellation { return CancellationError() }
        switch error {
        case let error as ActualAPIError: return error
        case let error as LocalFirstError: return error
        case let error as URLError: return ActualAPIError.transport(error.code)
        default: return ActualAPIError.transport(nil)
        }
    }

    /// The response as HTTP. Throws `invalidResponse` for anything else and
    /// `redirectRefused` when it is a redirect the custom headers forbid.
    static func http(
        _ response: URLResponse,
        redirects: CustomHTTPHeaderRedirectDelegate
    ) throws -> HTTPURLResponse {
        guard let httpResponse = response as? HTTPURLResponse else {
            throw ActualAPIError.invalidResponse
        }
        if redirects.refuses(httpResponse) { throw ActualAPIError.redirectRefused }
        return httpResponse
    }

    /// Throws the server's error for a status outside 2xx.
    static func requireSuccess(_ response: HTTPURLResponse, data: Data) throws {
        guard (200..<300).contains(response.statusCode) else {
            throw apiError(statusCode: response.statusCode, data: data)
        }
    }

    static func apiError(statusCode: Int, data: Data) -> ActualAPIError {
        structuredAPIError(from: data, statusCode: statusCode)
            ?? syncRejectionReason(from: data).map {
                .syncRejected(status: statusCode, reason: $0)
            }
            ?? .httpStatus(statusCode)
    }

    /// Actual's JSON error envelope (`status: "error"`, `reason`, `details`).
    /// With a `statusCode` the body need not say `status: "error"`.
    static func structuredAPIError(
        from data: Data,
        statusCode: Int? = nil
    ) -> ActualAPIError? {
        guard let response = try? JSONDecoder.actual.decode(ActualErrorResponse.self, from: data),
              statusCode != nil || response.status?.lowercased() == "error",
              response.reason != nil || response.details != nil || response.status?.lowercased() == "error" else {
            return nil
        }
        return .serverRejected(
            status: statusCode,
            reason: ActualServerErrorCategory.classify(reason: response.reason, details: response.details)
        )
    }

    /// Actual's sync endpoints reject a sync or upload with a bare text token
    /// (`file-has-reset`, `file-has-new-key`, …) instead of the JSON error
    /// envelope the account endpoints use. See `validateSyncedFile` and
    /// `validateUploadedFile` in Actual's sync server, and `sync-simple.js` for
    /// `clock-drift` / `invalid-timestamp`. Only the known protocol tokens are
    /// recognized, so unrelated text bodies keep the generic HTTP status error.
    private static func syncRejectionReason(from data: Data) -> ActualSyncRejectionReason? {
        guard let body = String(data: data, encoding: .utf8) else {
            return nil
        }
        return ActualSyncRejectionReason(
            rawValue: body.trimmingCharacters(in: .whitespacesAndNewlines)
        )
    }

    /// Actual's JSON error body.
    private struct ActualErrorResponse: Decodable {
        let status: String?
        let reason: String?
        let details: String?

        private enum CodingKeys: String, CodingKey {
            case status
            case reason
            case details
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            status = try? container.decode(String.self, forKey: .status)
            reason = try? container.decode(String.self, forKey: .reason)
            details = try? container.decode(String.self, forKey: .details)
        }
    }
}
