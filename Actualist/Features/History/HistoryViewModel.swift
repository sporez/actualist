import Foundation
import Observation

/// Screen state for the History sheet: loading, the LIFO undo flow, and errors.
/// Undo runs preview (on tap) and commit (on confirm), both through the
/// repository — the commit re-checks the conflict decision, so a stale review
/// refuses instead of clobbering newer values.
@MainActor
@Observable
final class HistoryViewModel {
    enum LoadState: Equatable {
        case idle
        case loading
        case loaded
        case failed(String)
    }

    /// One value owns the whole undo flow; no parallel bools. The review
    /// presentation stays attached while committing so the sheet can show
    /// progress in place.
    enum UndoState: Equatable {
        case idle
        case preparing(actionID: String)
        case reviewing(HistoryUndoReviewPresentation)
        case committing(HistoryUndoReviewPresentation)
        case failed(actionID: String, message: String)
    }

    private(set) var loadState: LoadState = .idle
    private(set) var rows: [HistoryRowModel] = []
    private(set) var undoState: UndoState = .idle

    private(set) var records: [BudgetActionRecord] = []
    private var categoryNames: [String: String] = [:]
    private var currency: BudgetCurrency = .usd
    private var currentModeIdentity: BudgetModeIdentity?
    private var privacyEnabled = false
    @ObservationIgnored private var preparationGeneration = OperationGeneration()
    @ObservationIgnored private var loadGeneration = OperationGeneration()

    var isPreparingUndoForRowID: String? {
        if case .preparing(let actionID) = undoState {
            return actionID
        }
        return nil
    }

    var committingActionID: String? {
        if case .committing(let presentation) = undoState {
            return presentation.actionID
        }
        return nil
    }

    /// The review sheet's identity, or nil when no review is presented.
    var activeReview: HistoryUndoReviewPresentation? {
        switch undoState {
        case .reviewing(let presentation), .committing(let presentation):
            return presentation
        case .idle, .preparing, .failed:
            return nil
        }
    }

    var undoFailureMessage: String? {
        if case .failed(_, let message) = undoState {
            return message
        }
        return nil
    }

    func load(using appState: AppState) async {
        guard let budgetID = appState.settings.selectedBudgetID else {
            loadState = .failed("Open a budget to see its history.")
            return
        }
        privacyEnabled = appState.settings.randomizedDisplayValuesEnabled
        currency = appState.localFirstStore.budgetCurrency(budgetID: budgetID)
        await load(
            budgetID: budgetID,
            history: appState.localFirstStore.history,
            budget: appState.budgetRepository
        )
    }

    func load(
        budgetID: String,
        history: any BudgetHistoryRepositoryProtocol,
        budget: any BudgetRepositoryProtocol
    ) async {
        let request = loadGeneration.begin()
        if rows.isEmpty {
            loadState = .loading
        }
        do {
            async let fetchedRecords = history.recentBudgetActions(budgetID: budgetID)
            async let fetchedNames = history.budgetActionCategoryNames(budgetID: budgetID)
            async let fetchedModeIdentity = budget.budgetModeIdentity(budgetID: budgetID)
            let loadedRecords = try await fetchedRecords
            let loadedNames = try await fetchedNames
            let identity = try await fetchedModeIdentity
            // A newer load owns the screen; an older response must not replace it.
            guard loadGeneration.isCurrent(request, requiringNotCancelled: false) else { return }
            records = loadedRecords
            categoryNames = loadedNames
            if let previousModeIdentity = currentModeIdentity,
               previousModeIdentity != identity {
                // A conversion invalidates every open budget undo review. The
                // database remains authoritative, but this prevents a stale
                // sheet or delayed prepare/commit from acting on old mode
                // context.
                preparationGeneration.begin()
                switch undoState {
                case .preparing, .reviewing, .committing:
                    undoState = .idle
                case .idle, .failed:
                    break
                }
            }
            currentModeIdentity = identity
            rebuildRows()
            loadState = .loaded
        } catch {
            guard loadGeneration.isCurrent(request, requiringNotCancelled: false) else { return }
            loadState = error.isCancellation ? (rows.isEmpty ? .idle : .loaded) : .failed(Self.loadFailureMessage(for: error))
        }
    }

    /// LIFO policy (Q2): the newest applied row that takes part in the undo order is
    /// the only row offering Undo (automatic posts never do).
    /// After that row is undone, the previous applied row becomes undoable.
    private func rebuildRows() {
        let undoableActionID = records.first {
            $0.status == .applied && BudgetActionUndoOrder.participates($0)
        }?.id
        rows = HistoryRowPresentation.rows(
            from: records,
            categoryNames: categoryNames,
            undoableActionID: undoableActionID,
            currentModeIdentity: currentModeIdentity,
            currency: currency,
            privacyEnabled: privacyEnabled
        )
    }

    /// Undo tap: fetch the live preview and present the review. A generation
    /// counter drops a stale prepare that finishes after the user cancelled.
    func beginUndo(_ row: HistoryRowModel, using appState: AppState) async {
        guard row.canUndo, undoState == .idle,
              let budgetID = appState.settings.selectedBudgetID else {
            return
        }
        let generation = preparationGeneration.begin()
        undoState = .preparing(actionID: row.id)
        do {
            let preview = try await appState.localFirstStore.history.budgetActionUndoPreview(
                actionID: row.id,
                budgetID: budgetID
            )
            guard preparationGeneration.isCurrent(generation, requiringNotCancelled: false),
                  undoState == .preparing(actionID: row.id) else {
                return
            }
            undoState = .reviewing(HistoryRowPresentation.undoReview(
                from: preview,
                records: records,
                fallbackSummary: row.title,
                categoryNames: categoryNames,
                currency: currency,
                privacyEnabled: privacyEnabled
            ))
        } catch {
            guard preparationGeneration.isCurrent(generation, requiringNotCancelled: false) else {
                return
            }
            undoState = error.isCancellation ? .idle : .failed(actionID: row.id, message: Self.undoFailureMessage(for: error))
        }
    }

    func cancelUndo() {
        switch undoState {
        case .preparing, .reviewing:
            preparationGeneration.begin()
            undoState = .idle
        case .idle, .committing, .failed:
            break
        }
    }

    /// Confirm: commit the undo, then reload rows so the undone marker and the
    /// new "newest applied" row reflect storage. Budget and other tabs refresh
    /// through `localDataRevision` after this method publishes the mutation.
    @discardableResult
    func confirmUndo(using appState: AppState) async -> Bool {
        guard case .reviewing(let presentation) = undoState,
              let budgetID = appState.settings.selectedBudgetID else {
            return false
        }
        let generation = preparationGeneration.current
        undoState = .committing(presentation)
        do {
            try await appState.localFirstStore.history.undoBudgetActionAndRefresh(
                actionID: presentation.actionID,
                budgetID: budgetID
            )
            appState.recordLocalDataMutation()
            guard preparationGeneration.isCurrent(generation, requiringNotCancelled: false),
                  undoState == .committing(presentation) else {
                return false
            }
            undoState = .idle
            await load(
                budgetID: budgetID,
                history: appState.localFirstStore.history,
                budget: appState.budgetRepository
            )
            return true
        } catch {
            guard preparationGeneration.isCurrent(generation, requiringNotCancelled: false),
                  undoState == .committing(presentation) else {
                return false
            }
            undoState = error.isCancellation ? .idle : .failed(
                actionID: presentation.actionID,
                message: Self.undoFailureMessage(for: error)
            )
            return false
        }
    }

    func dismissUndoFailure() {
        if case .failed = undoState {
            undoState = .idle
        }
    }

    private static func loadFailureMessage(for error: any Error) -> String {
        if let error = error as? LocalFirstError, let description = error.errorDescription {
            return description
        }
        return "History could not load. Pull to retry."
    }

    private static func undoFailureMessage(for error: any Error) -> String {
        if let error = error as? LocalFirstError, let description = error.errorDescription {
            return description
        }
        return "The undo could not be applied. Nothing was changed."
    }
}
