import Foundation

/// Pacing of SimpleFIN downloads in background runs. SimpleFIN Bridge expects
/// at most about 24 requests a day per access token and disables a token that
/// keeps exceeding that, while iOS may wake the app far more often than a bank
/// has news. Sync All is never paced.
enum SimpleFINRequestLimits {
    /// The shortest time between background downloads.
    static let minimumBackgroundInterval: TimeInterval = 4 * 60 * 60

    /// `preference` is the budget's synced `bank-sync-interval` in minutes. It
    /// lengthens the interval and never shortens it.
    static func backgroundInterval(preference: String?) -> TimeInterval {
        guard let minutes = preference.flatMap({ Int($0) }) else { return minimumBackgroundInterval }
        return max(minimumBackgroundInterval, TimeInterval(minutes) * 60)
    }

    /// A background download is due when the oldest successful sync among the
    /// accounts is at least `interval` old (an account never synced always is)
    /// and this device has not asked in the background within `interval`. The
    /// synced `last_sync` also counts Sync All and other devices; the device's
    /// own attempt covers a failed download, which stamps nothing.
    ///
    /// A time ahead of `now` was written under a wrong clock: a later attempt,
    /// or a sync more than `interval` ahead, does not hold a download back, so
    /// pacing recovers once the clock is right.
    static func isBackgroundDownloadDue(
        lastSyncEpochMilliseconds: [Int64?],
        lastAttempt: Date?,
        interval: TimeInterval,
        now: Date
    ) -> Bool {
        if let lastAttempt, (0..<interval).contains(now.timeIntervalSince(lastAttempt)) { return false }
        guard let oldest = lastSyncEpochMilliseconds.map({ $0 ?? 0 }).min() else { return false }
        let age = now.timeIntervalSince1970 - TimeInterval(oldest) / 1_000
        return age >= interval || age < -interval
    }
}
