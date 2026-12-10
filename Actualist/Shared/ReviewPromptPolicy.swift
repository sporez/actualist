import Foundation

/// What Actualist remembers on this device to decide when it may ask for an
/// App Store rating. Day values are local calendar days (`yyyy-MM-dd`).
struct ReviewPromptState: Codable, Equatable {
    var firstActiveDayID: String?
    var lastActiveDayID: String?
    var activeDayCount = 0
    var lastRequestDayID: String?
}

/// When the rating prompt may be requested: two weeks after first use, on at
/// least ten separate days of use, and no sooner than 90 days after the last
/// request. Apple decides whether a request actually shows the prompt.
enum ReviewPromptPolicy {
    static let minimumDaysSinceFirstUse = 14
    static let minimumActiveDays = 10
    static let minimumDaysBetweenRequests = 90

    /// Counts `todayID` as a day of use unless it was the last day counted.
    /// A day seen again after travel or a clock change may count twice; the
    /// thresholds leave room for that.
    static func recordingActiveDay(_ todayID: String, in state: ReviewPromptState) -> ReviewPromptState {
        guard state.lastActiveDayID != todayID else { return state }
        var updated = state
        if updated.firstActiveDayID == nil { updated.firstActiveDayID = todayID }
        updated.lastActiveDayID = todayID
        updated.activeDayCount += 1
        return updated
    }

    static func isEligible(_ state: ReviewPromptState, todayID: String) -> Bool {
        guard let firstDayID = state.firstActiveDayID,
              state.activeDayCount >= minimumActiveDays,
              isDay(todayID, atLeast: minimumDaysSinceFirstUse, daysAfter: firstDayID) else { return false }
        guard let lastRequestDayID = state.lastRequestDayID else { return true }
        return isDay(todayID, atLeast: minimumDaysBetweenRequests, daysAfter: lastRequestDayID)
    }

    /// `yyyy-MM-dd` values sort as text, so the comparison needs no calendar.
    private static func isDay(_ dayID: String, atLeast days: Int, daysAfter startDayID: String) -> Bool {
        guard let thresholdDayID = ActualDateOnly.shiftedDayID(startDayID, byDays: days) else { return false }
        return dayID >= thresholdDayID
    }
}
