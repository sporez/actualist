import Foundation
import Testing
@testable import Actualist

struct SimpleFINRequestLimitsTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let hour: TimeInterval = 3_600

    private func milliseconds(hoursAgo: Double) -> Int64 {
        Int64((now.timeIntervalSince1970 - hoursAgo * hour) * 1_000)
    }

    private func isDue(_ lastSync: [Int64?], attemptHoursAgo: Double? = nil, interval: TimeInterval? = nil) -> Bool {
        SimpleFINRequestLimits.isBackgroundDownloadDue(
            lastSyncEpochMilliseconds: lastSync,
            lastAttempt: attemptHoursAgo.map { now.addingTimeInterval(-$0 * hour) },
            interval: interval ?? SimpleFINRequestLimits.minimumBackgroundInterval,
            now: now
        )
    }

    @Test func theOldestSyncedAccountDecides() {
        #expect(!isDue([milliseconds(hoursAgo: 1), milliseconds(hoursAgo: 3.9)]))
        #expect(isDue([milliseconds(hoursAgo: 1), milliseconds(hoursAgo: 4)]))
        #expect(isDue([milliseconds(hoursAgo: 1), nil]))
        #expect(!isDue([]))
    }

    @Test func aRecentAttemptHoldsBackAnAccountThatNeverSynced() {
        #expect(!isDue([nil], attemptHoursAgo: 0))
        #expect(!isDue([nil], attemptHoursAgo: 3.9))
        #expect(isDue([nil], attemptHoursAgo: 4))
        #expect(!isDue([milliseconds(hoursAgo: 30)], attemptHoursAgo: 1))
    }

    @Test func thePreferenceOnlyLengthensTheInterval() {
        let minimum = SimpleFINRequestLimits.minimumBackgroundInterval
        for preference in [nil, "", "0", "15", "239", "-1440", "daily"] as [String?] {
            #expect(SimpleFINRequestLimits.backgroundInterval(preference: preference) == minimum, "\(preference ?? "nil")")
        }
        #expect(SimpleFINRequestLimits.backgroundInterval(preference: "720") == 12 * hour)
        #expect(!isDue([milliseconds(hoursAgo: 11)], interval: 12 * hour))
        #expect(isDue([milliseconds(hoursAgo: 12)], interval: 12 * hour))
    }
}
