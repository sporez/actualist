import Foundation
import Observation

/// A saved filter open in the filter editor.
struct SavedTransactionFilterEdit: Identifiable {
    let filter: SavedTransactionFilter
    let workflow: TransactionFilterWorkflow

    var id: String { filter.id }
}

@MainActor
@Observable
final class SavedTransactionFiltersCoordinator {
    typealias ApplyHandler = ([TransactionQueryCondition], TransactionQueryJoin) -> Void

    private(set) var filters: [SavedTransactionFilter] = []
    private(set) var isLoading = false
    private(set) var isSaving = false
    private(set) var unavailableMessage: String?
    private(set) var errorMessage: String?
    private(set) var statusMessage: String?
    /// Bumped once per saved, renamed or deleted filter; the sheet plays the success haptic from it.
    private(set) var mutationFeedback = 0
    var nameDraft = ""
    private(set) var filterBeingDeleted: SavedTransactionFilter?
    private(set) var filterBeingRenamed: SavedTransactionFilter?
    var renameDraft = ""
    private(set) var filterBeingEdited: SavedTransactionFilterEdit?
    /// Names for the ids in the conditions; nil until loaded.
    private var names: RuleEditorOptions?

    private let mutationContext: SavedTransactionFilterMutationContext
    private let repository: any SavedTransactionFilterRepositoryProtocol
    private let conditions: [RuleCondition]?
    private let join: RuleConditionJoin
    private let currency: BudgetCurrency
    private let loadNames: () async -> RuleEditorOptions?
    private let onApply: ApplyHandler
    @ObservationIgnored private var generation = OperationGeneration()

    var budgetID: String { mutationContext.budgetID }

    /// What "Save Filter" would store. Empty while the list has no conditions.
    var currentConditionTexts: [String] {
        guard conditions != nil else { return ["Some conditions cannot be saved as a filter"] }
        return SavedTransactionFilterPresentation.conditionTexts(conditions, options: names, currency: currency)
    }

    var currentJoinText: String? {
        SavedTransactionFilterPresentation.joinText(conditionCount: conditions?.count ?? 0, join: join)
    }

    var hasCurrentConditions: Bool { conditions?.isEmpty != true }

    var canSaveCurrentConditions: Bool {
        conditions?.isEmpty == false && !isSaving
            && !nameDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func conditionTexts(of filter: SavedTransactionFilter) -> [String] {
        SavedTransactionFilterPresentation.conditionTexts(filter.conditions, options: names, currency: currency)
    }

    func joinText(of filter: SavedTransactionFilter) -> String? {
        SavedTransactionFilterPresentation.joinText(
            conditionCount: filter.conditions?.count ?? 0,
            join: filter.conditionsOperation.flatMap(RuleConditionJoin.init(rawValue:)) ?? .and
        )
    }

    init(
        mutationContext: SavedTransactionFilterMutationContext,
        repository: any SavedTransactionFilterRepositoryProtocol,
        conditions: [TransactionQueryCondition],
        join: TransactionQueryJoin,
        currency: BudgetCurrency = .usd,
        loadNames: @escaping () async -> RuleEditorOptions? = { nil },
        onApply: @escaping ApplyHandler
    ) {
        self.mutationContext = mutationContext
        self.repository = repository
        let decodedConditions = conditions.compactMap(RuleCondition.init(savedQueryCondition:))
        self.conditions = decodedConditions.count == conditions.count ? decodedConditions : nil
        self.join = RuleConditionJoin(rawValue: join.rawValue) ?? .and
        self.currency = currency
        self.loadNames = loadNames
        self.onApply = onApply
    }

    func load() async {
        let request = generation.begin()
        isLoading = true
        errorMessage = nil
        statusMessage = nil
        defer {
            if generation.isCurrent(request, requiringNotCancelled: false) { isLoading = false }
        }
        do {
            let result = try await repository.refreshSavedTransactionFilters(budgetID: mutationContext.budgetID)
            guard generation.isCurrent(request, requiringNotCancelled: false), !Task.isCancelled else { return }
            switch result {
            case .available(let filters):
                self.filters = filters.filter { !$0.tombstone }
                unavailableMessage = nil
                let names = await loadNames()
                guard generation.isCurrent(request, requiringNotCancelled: false), !Task.isCancelled else { return }
                self.names = names
            case .unavailable(let message):
                filters = []
                unavailableMessage = message
            }
        } catch is CancellationError {
            return
        } catch {
            guard generation.isCurrent(request, requiringNotCancelled: false), let reason = error.userFacingMessage else { return }
            errorMessage = reason
        }
    }

    func cancel() {
        generation.begin()
        isLoading = false
    }

    func apply(_ filter: SavedTransactionFilter) {
        guard filter.isSupported,
              let conditions = filter.queryConditions,
              let join = filter.queryJoin else { return }
        onApply(conditions, join)
    }

    func saveCurrentConditions() async {
        guard canSaveCurrentConditions, let conditions else { return }
        let draft = SavedTransactionFilterDraft(
            name: nameDraft.trimmingCharacters(in: .whitespacesAndNewlines), conditions: conditions, join: join
        )
        switch await write(fallback: "The filter was not saved. Try again.", {
            try await repository.createSavedTransactionFilter(context: mutationContext, draft: draft)
        }) {
        case .saved: nameDraft = ""
        case .refused(let message): errorMessage = message
        case .abandoned: break
        }
    }

    // MARK: - Edit

    func beginEdit(_ filter: SavedTransactionFilter) {
        guard filter.isSupported, let conditions = filter.queryConditions, let join = filter.queryJoin else { return }
        errorMessage = nil
        filterBeingEdited = SavedTransactionFilterEdit(
            filter: filter,
            workflow: TransactionFilterWorkflow(conditions: conditions, join: join, currency: currency)
        )
    }

    func endEdit() {
        filterBeingEdited = nil
    }

    /// Writes the edited conditions over the saved filter. A refusal shows in the editor, which stays open.
    func confirmEdit(_ edit: SavedTransactionFilterEdit) async -> Bool {
        guard !isSaving, let edited = edit.workflow.validatedConditions() else { return false }
        let conditions = edited.compactMap(RuleCondition.init(savedQueryCondition:))
        guard conditions.count == edited.count else { return false }
        let update = SavedTransactionFilterUpdate(
            filterID: edit.filter.id, name: edit.filter.name, conditions: conditions,
            join: RuleConditionJoin(rawValue: edit.workflow.conditionsJoin.rawValue)
        )
        switch await write(fallback: "The filter was not changed. Try again.", {
            try await repository.updateSavedTransactionFilter(context: mutationContext, update: update)
        }) {
        case .saved: return true
        case .refused(let message): edit.workflow.showSaveFailure(message)
        case .abandoned: break
        }
        return false
    }

    // MARK: - Rename and delete

    func beginRename(_ filter: SavedTransactionFilter) {
        guard filter.isSupported else { return }
        filterBeingRenamed = filter
        renameDraft = filter.name
        errorMessage = nil
    }

    func cancelRename() {
        filterBeingRenamed = nil
        errorMessage = nil
    }

    /// Takes the filter its dialog was built with: SwiftUI clears the presented item as the dialog
    /// closes, before a task started by its button runs.
    func confirmRename(_ filter: SavedTransactionFilter) async {
        guard !isSaving else { return }
        let update = SavedTransactionFilterUpdate(
            filterID: filter.id, name: renameDraft.trimmingCharacters(in: .whitespacesAndNewlines),
            conditions: nil, join: nil
        )
        switch await write(fallback: "The filter was not renamed. Try again.", {
            try await repository.updateSavedTransactionFilter(context: mutationContext, update: update)
        }) {
        case .saved:
            filterBeingRenamed = nil
        case .refused(let message):
            errorMessage = message
            filterBeingRenamed = filter
        case .abandoned:
            break
        }
    }

    func requestDelete(_ filter: SavedTransactionFilter) {
        filterBeingDeleted = filter
    }

    func cancelDelete() {
        filterBeingDeleted = nil
    }

    /// Takes the filter its dialog was built with, as `confirmRename` does.
    func confirmDelete(_ filter: SavedTransactionFilter) async {
        guard !isSaving else { return }
        filterBeingDeleted = nil
        if case .refused(let message) = await write(fallback: "The filter was not deleted. Try again.", {
            try await repository.deleteSavedTransactionFilter(context: mutationContext, filterID: filter.id)
        }) {
            errorMessage = message
        }
    }

    // MARK: - Writes

    private enum WriteOutcome {
        case saved
        case refused(String)
        /// Cancelled, or the budget session it was made for is gone.
        case abandoned
    }

    private func write(
        fallback: String,
        _ operation: () async throws -> SavedTransactionFilterMutationResult
    ) async -> WriteOutcome {
        let request = generation.begin()
        isLoading = false
        isSaving = true
        errorMessage = nil
        defer { isSaving = false }
        do {
            let result = try await operation()
            guard generation.isCurrent(request, requiringNotCancelled: false), result.sessionCurrent else { return .abandoned }
            acceptMutationResult(result)
            return .saved
        } catch {
            guard generation.isCurrent(request, requiringNotCancelled: false), !error.isCancellation else { return .abandoned }
            return .refused(error.sanitizedMessage(fallback: fallback))
        }
    }

    private func acceptMutationResult(_ result: SavedTransactionFilterMutationResult) {
        if result.changed { mutationFeedback &+= 1 }
        if let refreshedFilters = result.filters {
            filters = refreshedFilters.filter { !$0.tombstone }
        }
        statusMessage = result.refreshPending && result.changed
            ? "Saved. Reopen this list to see the update."
            : nil
    }
}
