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

    private(set) var isRequestPending = false
    /// Changes with every success that may prompt, so the host restarts its wait.
    private(set) var requestRevision = 0

    @ObservationIgnored private var state: ReviewPromptState
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let isEnabled: Bool
    /// The development launch flag `-actualist-review-prompt-now`.
    @ObservationIgnored private let ignoresUsageRules: Bool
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
        guard canRequest(now: now) else { return }
        isRequestPending = true
        requestRevision &+= 1
    }

    /// Returns true, and records today as the last request, when the host
    /// should ask now. Apple does not say whether the prompt appeared, so
    /// every request starts the 90-day wait.
    func beginRequest(now: Date = Date()) -> Bool {
        guard isRequestPending else { return false }
        isRequestPending = false
        guard canRequest(now: now) else { return false }
        state.lastRequestDayID = ActualDateOnly.today(now: now)
        save()
        return true
    }

    private func canRequest(now: Date) -> Bool {
        guard isEnabled else { return false }
        return ignoresUsageRules || (!isSuppressed()
            && ReviewPromptPolicy.isEligible(state, todayID: ActualDateOnly.today(now: now)))
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(state) else { return }
        defaults.set(data, forKey: Self.defaultsKey)
    }
}
