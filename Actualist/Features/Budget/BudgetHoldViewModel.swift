import Foundation
import Observation

@MainActor
@Observable
final class BudgetHoldViewModel {
    struct Draft {
        let review: BudgetHoldReview
        var text: String
        var error: String?
    }

    enum State {
        case idle
        case loading
        case editing(Draft)
        case reviewingRelease(Draft)
        case saving(Draft)
        case failed(String)
        case completed
        case invalidated
    }

    let target: BudgetHoldTarget
    private let locale: Locale
    @ObservationIgnored private var generation = OperationGeneration()
    private(set) var state: State = .idle

    init(target: BudgetHoldTarget, locale: Locale = .current) {
        self.target = target
        self.locale = locale
    }

    var draft: Draft? {
        switch state {
        case .editing(let draft), .reviewingRelease(let draft), .saving(let draft): draft
        default: nil
        }
    }

    var isSaving: Bool {
        if case .saving = state { return true }
        return false
    }

    var isLoading: Bool {
        if case .loading = state { return true }
        return false
    }

    var isReviewingRelease: Bool {
        if case .reviewingRelease = state { return true }
        return false
    }

    var errorMessage: String? {
        if case .failed(let message) = state { return message }
        return draft?.error
    }

    var amountText: String { draft?.text ?? "" }
    var monthTitle: String { BudgetMonthNavigationPresentation.title(for: target.month) }

    private var nextMonth: String { BudgetViewportModel.monthID(target.month, offsetBy: 1) }
    var monthContext: String {
        "\(monthTitle) → \(BudgetMonthNavigationPresentation.title(for: nextMonth))"
    }
    var nextMonthName: String {
        ActualDateDisplay.monthName(nextMonth, locale: locale) ?? nextMonth
    }
    var holdTitle: String { "Hold for \(nextMonthName)" }
    var hasHeldMoney: Bool { (draft?.review.heldAmount ?? 0) > 0 }

    var amount: Int? {
        guard let draft else { return nil }
        return BudgetHoldAmountInput.amount(
            from: draft.text, available: draft.review.holdableAmount, currency: draft.review.currency
        )
    }

    /// The typed amount is more than is left to budget, so the hold is limited to what is left.
    var isLimitedToAvailable: Bool {
        guard let draft else { return false }
        return BudgetHoldAmountInput.exceedsAvailable(
            text: draft.text, available: draft.review.holdableAmount, currency: draft.review.currency
        )
    }

    var amountDisplayText: String {
        guard let draft else { return "—" }
        return amount.map(draft.review.currency.formatted) ?? draft.text
    }

    var canHold: Bool {
        guard canEnterHold, let amount, let draft else { return false }
        let total = draft.review.manualHeldAmount.addingReportingOverflow(amount)
        return !total.overflow && total.partialValue >= 0 && total.partialValue <= Money.maximumUserAmountMinorUnits
    }

    var canEnterHold: Bool {
        guard case .editing(let draft) = state, draft.error == nil else { return false }
        return draft.review.holdableAmount > 0
    }

    var holdExplanation: String {
        if isLimitedToAvailable, canEnterHold {
            return "That is more than is left in To Budget. Only \(availableText) will be held."
        }
        if let review = draft?.review, review.isAutomaticHold {
            return "An automatic hold is set for this month. Holding an amount here replaces it. Automatic holds for later months stay on."
        }
        if (draft?.review.holdableAmount ?? 0) <= 0 {
            return "There is no money left in To Budget to hold this month. You can still release an existing hold."
        }
        return "Set aside money from To Budget for \(nextMonthName). Bank balances and category budgets will not change."
    }

    var canRelease: Bool {
        guard case .editing(let draft) = state, draft.error == nil else { return false }
        return draft.review.heldAmount > 0
    }

    var availableText: String { draft.map { $0.review.currency.formatted($0.review.holdableAmount) } ?? "—" }
    var heldText: String { draft.map { $0.review.currency.formatted($0.review.heldAmount) } ?? "—" }

    var resultingAvailableText: String {
        guard canHold, let draft, let amount else { return "—" }
        return draft.review.currency.formatted(draft.review.holdableAmount - amount)
    }

    var resultingHeldText: String {
        guard canHold, let draft, let amount else { return "—" }
        return draft.review.currency.formatted(draft.review.manualHeldAmount + amount)
    }

    var releaseTitle: String {
        guard let review = draft?.review else { return "Release Held Money" }
        if review.manualHeldAmount != 0 && review.automaticHeldAmount != 0 { return "Remove Manual Hold" }
        return review.isAutomaticHold ? "Turn Off Automatic Hold" : "Release Held Money"
    }

    var releaseConfirmationTitle: String {
        draft?.review.automaticHeldAmount == 0 ? "Release All" : releaseTitle
    }

    var releaseMessage: String {
        guard let review = draft?.review else { return "" }
        if review.manualHeldAmount != 0 && review.automaticHeldAmount != 0 {
            return "Remove your manual hold of \(review.currency.formatted(review.manualHeldAmount))? The automatic hold of \(review.currency.formatted(review.automaticHeldAmount)) will apply instead. You can turn that off separately afterward."
        }
        if review.isAutomaticHold {
            return "Release \(review.currency.formatted(review.heldAmount)) back to \(monthTitle)? Automatic holds for later months stay on."
        }
        return "Release the full \(review.currency.formatted(review.heldAmount)) held for next month back to \(monthTitle)?"
    }

    func setAmountText(_ text: String) {
        guard case .editing(var draft) = state else { return }
        draft.text = BudgetHoldAmountInput.fieldText(typed: text, currency: draft.review.currency)
        state = .editing(draft)
    }

    func useAllAvailable() {
        guard canEnterHold, case .editing(var draft) = state else { return }
        draft.text = BudgetHoldAmountInput.text(
            amount: max(0, draft.review.holdableAmount), currency: draft.review.currency
        )
        state = .editing(draft)
    }

    func requestRelease() {
        guard canRelease, let draft else { return }
        state = .reviewingRelease(draft)
    }

    func cancelRelease() {
        guard case .reviewingRelease(let draft) = state else { return }
        state = .editing(draft)
    }

    func cancel() {
        guard !isSaving else { return }
        invalidate()
    }

    func invalidate() {
        generation.begin()
        state = .invalidated
    }

    func load(using appState: AppState) async {
        guard contextIsCurrent(appState) else { invalidate(); return }
        await load(repository: appState.localFirstStore.holds)
    }

    func prepare(using appState: AppState) async {
        guard case .idle = state else { return }
        await load(using: appState)
    }

    func load(repository: any BudgetHoldRepositoryProtocol) async {
        guard !isSaving else { return }
        let request = generation.begin()
        let previousText = draft?.text
        state = .loading
        do {
            let review = try await repository.budgetHoldReview(budgetID: target.budgetID, month: target.month)
            guard generation.isCurrent(request, requiringNotCancelled: false) else { return }
            try Task.checkCancellation()
            guard review.month == target.month, review.modeIdentity == target.modeIdentity else {
                state = .failed(BudgetModeWriteError.budgetChanged.localizedDescription)
                return
            }
            state = .editing(Draft(
                review: review,
                text: previousText ?? BudgetHoldAmountInput.text(
                    amount: max(0, review.holdableAmount), currency: review.currency
                )
            ))
        } catch {
            guard generation.isCurrent(request, requiringNotCancelled: false) else { return }
            state = error.userFacingMessage.map(State.failed) ?? .idle
        }
    }

    /// How a submit ended. `committedButInvalidated` means the repository
    /// committed the write but the sheet was invalidated while it ran, so the
    /// caller must still publish the data mutation.
    enum SubmitOutcome: Equatable {
        case completed
        case failed
        case committedButInvalidated
    }

    func submitHold(using appState: AppState) async -> Bool {
        guard contextIsCurrent(appState) else { invalidate(); return false }
        let outcome = await holdOutcome(repository: appState.localFirstStore.holds)
        return finish(outcome, using: appState)
    }

    func submitRelease(using appState: AppState) async -> Bool {
        guard contextIsCurrent(appState) else { invalidate(); return false }
        let outcome = await releaseOutcome(repository: appState.localFirstStore.holds)
        return finish(outcome, using: appState)
    }

    private func finish(_ outcome: SubmitOutcome, using appState: AppState) -> Bool {
        if outcome != .failed { appState.recordLocalDataMutation() }
        guard contextIsCurrent(appState) else { invalidate(); return false }
        return outcome == .completed
    }

    func submitHold(repository: any BudgetHoldRepositoryProtocol) async -> Bool {
        await holdOutcome(repository: repository) == .completed
    }

    func submitRelease(repository: any BudgetHoldRepositoryProtocol) async -> Bool {
        await releaseOutcome(repository: repository) == .completed
    }

    func holdOutcome(repository: any BudgetHoldRepositoryProtocol) async -> SubmitOutcome {
        guard canHold, let amount else { return .failed }
        return await submit(.hold(amount: amount), repository: repository)
    }

    func releaseOutcome(repository: any BudgetHoldRepositoryProtocol) async -> SubmitOutcome {
        // SwiftUI may dismiss the alert binding before its action's Task starts.
        guard isReviewingRelease || canRelease else { return .failed }
        return await submit(.reset, repository: repository)
    }

    private func submit(_ command: BudgetHoldCommand, repository: any BudgetHoldRepositoryProtocol) async -> SubmitOutcome {
        guard var draft else { return .failed }
        let request = generation.current
        state = .saving(draft)
        do {
            let loaded = try await repository.applyBudgetHoldAndRefresh(
                command: command, review: draft.review, budgetID: target.budgetID
            )
            // The repository already committed. Invalidation only means the sheet
            // no longer owns the result, so callers must still publish it.
            guard generation.isCurrent(request, requiringNotCancelled: false) else { return .committedButInvalidated }
            // Committed with the month not yet read back: the caller's
            // local-data mutation publish refreshes the screen.
            if let loaded, loaded.selectedMonth != target.month || loaded.modeIdentity != target.modeIdentity {
                invalidate()
                return .committedButInvalidated
            }
            state = .completed
            return .completed
        } catch {
            guard generation.isCurrent(request, requiringNotCancelled: false) else { return .failed }
            draft.error = error.userFacingMessage
            state = .editing(draft)
            return .failed
        }
    }

    private func contextIsCurrent(_ appState: AppState) -> Bool {
        appState.settings.selectedBudgetID == target.budgetID
            && !appState.settings.randomizedDisplayValuesEnabled
    }
}
