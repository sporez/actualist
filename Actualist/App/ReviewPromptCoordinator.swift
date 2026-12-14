import Foundation
import Observation

/// Counts the days Actualist is used and, after a successful budgeting action
/// once `ReviewPromptPolicy` allows it, marks an App Store rating request for
/// `ReviewPromptHost` to make when nothing else is on screen.
@MainActor
@Observable
final class ReviewPromptCoordinator {
    static let defaultsKey = "actualist.reviewPrompt.v1"

    /// Development and UI-test builds would show Apple's prompt every time.
    nonisolated static let isEnabledInThisBuild: Bool = {
        #if DEBUG
        false
        #else
        true
        #endif
    }()

    /// One step of a rating request, newest first, for Settings → Developer.
    struct Event: Identifiable {
        let id = UUID()
        let date: Date
        let message: String
    }

    private static let maximumEvents = 30

    private(set) var isRequestPending = false
    /// Changes with every success that may prompt, so the host restarts its wait.
    private(set) var requestRevision = 0
    private(set) var state: ReviewPromptState
    private(set) var events: [Event] = []

    @ObservationIgnored private let defaults: UserDefaults
    let isEnabled: Bool
    /// The development launch flag `-actualist-review-prompt-now`.
    let ignoresUsageRules: Bool
    @ObservationIgnored private let isSuppressed: @MainActor () -> Bool

    init(
        defaults: UserDefaults = .standard,
        isEnabled: Bool = ReviewPromptCoordinator.isEnabledInThisBuild,
        ignoresUsageRules: Bool = false,
        isSuppressed: @escaping @MainActor () -> Bool
    ) {
        self.defaults = defaults
        self.isEnabled = isEnabled || ignoresUsageRules
        self.ignoresUsageRules = ignoresUsageRules
        self.isSuppressed = isSuppressed
        state = defaults.data(forKey: Self.defaultsKey)
            .flatMap { try? JSONDecoder().decode(ReviewPromptState.self, from: $0) }
            ?? ReviewPromptState()
    }

    func recordActiveDay(now: Date = Date()) {
        let updated = ReviewPromptPolicy.recordingActiveDay(ActualDateOnly.today(now: now), in: state)
        guard updated != state else { return }
        state = updated
        save()
    }

    /// A budget assignment, Move Money, Apply Templates or a saved transaction.
    func recordSuccessfulAction(now: Date = Date()) {
        if let reason = refusal(now: now) {
            record("Success, not asking: \(reason)", now: now)
            return
        }
        isRequestPending = true
        requestRevision &+= 1
        record("Success, asking once the screen settles", now: now)
    }

    /// Returns true, and records today as the last request, when the host
    /// should ask now. Apple does not say whether the prompt appeared, so
    /// every request starts the 90-day wait.
    func beginRequest(now: Date = Date()) -> Bool {
        guard isRequestPending else { return false }
        isRequestPending = false
        if let reason = refusal(now: now) {
            record("Not asking: \(reason)", now: now)
            return false
        }
        state.lastRequestDayID = ActualDateOnly.today(now: now)
        save()
        record("Asked Apple for the rating prompt", now: now)
        return true
    }

    /// The host found the screen busy; the next success tries again.
    func recordSkippedRequest(_ reason: String, now: Date = Date()) {
        record("Skipped: \(reason)", now: now)
    }

    /// Why a request is refused now, or nil when it may go ahead.
    private func refusal(now: Date) -> String? {
        guard isEnabled else { return "turned off in this build" }
        if ignoresUsageRules { return nil }
        if isSuppressed() { return "demo mode" }
        guard ReviewPromptPolicy.isEligible(state, todayID: ActualDateOnly.today(now: now)) else {
            return "usage or 90-day rule not met"
        }
        return nil
    }

    private func record(_ message: String, now: Date) {
        events.insert(Event(date: now, message: message), at: 0)
        if events.count > Self.maximumEvents { events.removeLast() }
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(state) else { return }
        defaults.set(data, forKey: Self.defaultsKey)
    }
}
