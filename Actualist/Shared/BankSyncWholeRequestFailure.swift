import Foundation

/// Why a whole `/simplefin/transactions` request failed, classified from the
/// server's error code. The server's `reason` text is untrusted and is never
/// decoded, stored or shown; Actual sends one fixed reason per code, so the
/// copy here is derived from the code alone. A key saved on this device
/// produces the same codes, so the copy also says which side failed.
enum BankSyncWholeRequestFailure: String, Codable, Equatable, Sendable, CaseIterable {
    case serverDown = "server-down"
    case accessRejected = "access-rejected"
    case timedOut = "timed-out"
    case rateLimited = "rate-limited"
    case other

    /// Where the failed download came from: the Actual server's SimpleFIN routes, or the SimpleFIN
    /// key saved on this device.
    enum Route: Codable, Equatable, Sendable {
        case server
        case device
    }

    /// Nil when the code is absent: the request itself did not fail.
    static func classify(errorCode: String?) -> Self? {
        guard let errorCode, !errorCode.isEmpty else {
            return nil
        }
        switch errorCode.uppercased() {
        case "SERVER_DOWN":
            return .serverDown
        case "INVALID_ACCESS_TOKEN", "UNAUTHORIZED", "INVALID_CREDENTIALS":
            return .accessRejected
        case "TIMED_OUT":
            return .timedOut
        case "RATE_LIMIT_EXCEEDED":
            return .rateLimited
        default:
            return .other
        }
    }

    /// Follows the other accounts' result when the run also synced Enable
    /// Banking accounts.
    func otherAccountsNote(on route: Route) -> String {
        switch (self, route) {
        case (.serverDown, .server):
            "SimpleFIN accounts were not synced: your Actual server could not reach SimpleFIN."
        case (.serverDown, .device):
            "SimpleFIN accounts were not synced: this device could not reach SimpleFIN."
        case (.accessRejected, .server):
            "SimpleFIN accounts were not synced: SimpleFIN no longer accepts the saved access."
        case (.accessRejected, .device):
            "SimpleFIN accounts were not synced: SimpleFIN no longer accepts the key saved on this device."
        case (.timedOut, _):
            "SimpleFIN accounts were not synced: SimpleFIN took too long to answer."
        case (.rateLimited, _):
            "SimpleFIN accounts were not synced: SimpleFIN is limiting requests."
        case (.other, .server):
            "SimpleFIN accounts were not synced: your Actual server reported an error."
        case (.other, .device):
            "SimpleFIN accounts were not synced: SimpleFIN sent an answer this device could not use."
        }
    }

    /// The run result shown on the Bank Sync screen and stored as the last run.
    func summary(on route: Route) -> String {
        switch (self, route) {
        case (.serverDown, .server):
            "Bank Sync could not run. Your Actual server could not reach SimpleFIN. Try again later."
        case (.serverDown, .device):
            "Bank Sync could not run. This device could not reach SimpleFIN. Try again later."
        case (.accessRejected, .server):
            "Bank Sync could not run. SimpleFIN no longer accepts the saved access. Set up SimpleFIN again, then relink your accounts."
        case (.accessRejected, .device):
            "Bank Sync could not run. SimpleFIN no longer accepts the key saved on this device. Enter a new setup token."
        case (.timedOut, _):
            "Bank Sync could not run. SimpleFIN took too long to answer. Try again later."
        case (.rateLimited, _):
            "Bank Sync could not run. SimpleFIN is limiting requests. Try again later."
        case (.other, .server):
            "Bank Sync failed on your Actual server. Try again later."
        case (.other, .device):
            "Bank Sync failed. SimpleFIN sent an answer this device could not use. Try again later."
        }
    }
}
