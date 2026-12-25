import AppIntents
import Observation

/// Opens the watch app on its log screen. This file is in the app and the complications,
/// because the system runs a foreground intent in the app.
struct OpenWatchLogIntent: AppIntent {
    static let title: LocalizedStringResource = "Log Transaction"
    static let description = IntentDescription("Opens the log screen.")
    static let isDiscoverable = false
    static var supportedModes: IntentModes { .foreground(.immediate) }

    @MainActor
    func perform() async throws -> some IntentResult {
        WatchLogRequest.shared.isPending = true
        return .result()
    }
}

/// Holds the request until the app shows it. On a cold launch the intent can run before
/// the first view exists.
@MainActor
@Observable
final class WatchLogRequest {
    static let shared = WatchLogRequest()

    fileprivate(set) var isPending = false

    /// True once per request.
    func take() -> Bool {
        defer { isPending = false }
        return isPending
    }
}
