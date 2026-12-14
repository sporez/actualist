import Testing
@testable import Actualist

struct ReviewPromptPolicyTests {
    private static let tenDaysFromJanuary1 = ReviewPromptState(
        firstActiveDayID: "2026-01-01",
        lastActiveDayID: "2026-01-12",
        activeDayCount: 10
    )

    @Test(arguments: [
        (tenDaysFromJanuary1, "2026-01-15", true),
        (tenDaysFromJanuary1, "2026-01-14", false),
        (ReviewPromptState(firstActiveDayID: "2026-01-01", activeDayCount: 9), "2026-02-01", false),
        (ReviewPromptState(activeDayCount: 30), "2026-02-01", false),
        (ReviewPromptState(firstActiveDayID: "2026-01-01", activeDayCount: 30, lastRequestDayID: "2026-01-15"), "2026-04-14", false),
        (ReviewPromptState(firstActiveDayID: "2026-01-01", activeDayCount: 30, lastRequestDayID: "2026-01-15"), "2026-04-15", true),
    ])
    func eligibilityNeedsTwoWeeksTenDaysAndNinetyDaysSinceTheLastRequest(
        state: ReviewPromptState, todayID: String, expected: Bool
    ) {
        #expect(ReviewPromptPolicy.isEligible(state, todayID: todayID) == expected)
    }

    @Test func eachDayCountsOnceAndTheFirstDayStays() {
        var state = ReviewPromptState()
        state = ReviewPromptPolicy.recordingActiveDay("2026-01-01", in: state)
        state = ReviewPromptPolicy.recordingActiveDay("2026-01-01", in: state)
        state = ReviewPromptPolicy.recordingActiveDay("2026-01-03", in: state)

        #expect(state == ReviewPromptState(
            firstActiveDayID: "2026-01-01",
            lastActiveDayID: "2026-01-03",
            activeDayCount: 2
        ))
    }
}
