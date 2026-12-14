import Foundation
import Testing
@testable import Actualist

@MainActor
struct ReviewPromptCoordinatorTests {
    private static func noon(_ dayID: String) throws -> Date {
        try #require(ActualDateOnly.noonDate(fromDayID: dayID))
    }

    private static func makeDefaults() throws -> UserDefaults {
        try #require(UserDefaults(suiteName: "ActualistTests.\(UUID().uuidString)"))
    }

    @Test func successRequestsOnlyOnceAllowedAndTheRequestStartsTheWait() throws {
        let defaults = try Self.makeDefaults()
        let coordinator = ReviewPromptCoordinator(defaults: defaults, isEnabled: true, isSuppressed: { false })
        for day in 1...10 {
            coordinator.recordActiveDay(now: try Self.noon(String(format: "2026-01-%02d", day)))
        }

        coordinator.recordSuccessfulAction(now: try Self.noon("2026-01-14"))
        #expect(!coordinator.isRequestPending)

        coordinator.recordSuccessfulAction(now: try Self.noon("2026-01-15"))
        #expect(coordinator.isRequestPending)
        #expect(coordinator.beginRequest(now: try Self.noon("2026-01-15")))
        #expect(!coordinator.isRequestPending)

        // A relaunch reads the saved request day and waits 90 days from it.
        let relaunched = ReviewPromptCoordinator(defaults: defaults, isEnabled: true, isSuppressed: { false })
        relaunched.recordSuccessfulAction(now: try Self.noon("2026-04-14"))
        #expect(!relaunched.isRequestPending)
        relaunched.recordSuccessfulAction(now: try Self.noon("2026-04-15"))
        #expect(relaunched.isRequestPending)
    }

    @Test func launchFlagRequestsOnFirstUseEvenInADisabledBuildOrDemo() throws {
        let coordinator = ReviewPromptCoordinator(
            defaults: try Self.makeDefaults(),
            isEnabled: false,
            ignoresUsageRules: true,
            isSuppressed: { true }
        )

        coordinator.recordSuccessfulAction(now: try Self.noon("2026-01-01"))

        #expect(coordinator.isRequestPending)
        #expect(coordinator.beginRequest(now: try Self.noon("2026-01-01")))
    }

    @Test(arguments: [(false, false), (true, true)])
    func disabledBuildsAndDemoModeNeverRequest(isEnabled: Bool, isSuppressed: Bool) throws {
        let defaults = try Self.makeDefaults()
        let coordinator = ReviewPromptCoordinator(defaults: defaults, isEnabled: isEnabled, isSuppressed: { isSuppressed })
        for day in 1...10 {
            coordinator.recordActiveDay(now: try Self.noon(String(format: "2026-01-%02d", day)))
        }

        coordinator.recordSuccessfulAction(now: try Self.noon("2026-02-01"))

        #expect(!coordinator.isRequestPending)
        #expect(!coordinator.beginRequest(now: try Self.noon("2026-02-01")))
    }
}
