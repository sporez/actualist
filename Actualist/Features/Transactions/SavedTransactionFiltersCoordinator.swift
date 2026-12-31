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
    typealias FilterHandler = (SavedTransactionFilter) -> Void

    private enum LoadState {
        case unread, loading, finished
    }

    private var loadState: LoadState = .unread
    var isLoading: Bool { loadState != .finished }
    private(set) var filters: [SavedTransactionFilter] = []
    private(set) var isSaving = false
    private(set) var unavailableMessage: String?
    private(set) var errorMessage: String?
    private(set) var statusMessage: String?
    /// Bumped once per saved, renamed or deleted filter; the sheet plays the success haptic from it.
    private(set) var mutationFeedback = 0
    var nameDraft = ""
    /// Whether the filter being created also becomes Spending's default. Off each time the sheet opens.
    var setsCreatedFilterAsDefault = false
    private(set) var filterBeingDeleted: SavedTransactionFilter?
    private(set) var filterBeingRenamed: SavedTransactionFilter?
    var renameDraft = ""
    private(set) var filterBeingEdited: SavedTransactionFilterEdit?
    /// Names for the ids in the conditions; nil until loaded.
    private var names: RuleEditorOptions?

    private let mutationContext: SavedTransactionFilterMutationContext
    private let repository: any SavedTransactionFilterRepositoryProtocol
    /// The list's conditions and how they are joined.
    private var query: TransactionFeedQuery
    /// The saved filter the list is showing.
    private var activeFilterID: String?
    /// Spending's default filter; nil for an account's list, which has none.
    private let defaultFilterStore: (any SpendingDefaultFilterStore)?
    private let currency: BudgetCurrency
    private let currentRevisions: () -> (filters: UInt64, latest: UInt64)?
    @ObservationIgnored private var changes = BudgetChangeCursor()
    private let loadNames: () async -> RuleEditorOptions?
    private let onApply: FilterHandler
    private let onActiveFilterSaved: FilterHandler
    @ObservationIgnored private var generation = OperationGeneration()

    var budgetID: String { mutationContext.budgetID }

    /// `query`'s conditions as a saved filter stores them, nil when one cannot be saved.
    private var conditions: [RuleCondition]? {
        let stored = query.conditions.compactMap(RuleCondition.init(savedQueryCondition:))
        return stored.count == query.conditions.count ? stored : nil
    }

    private var join: RuleConditionJoin { RuleConditionJoin(rawValue: query.conditionsJoin.rawValue) ?? .and }

    /// The saved filter the list came from, once its conditions were changed there and can be saved over it.
    var modifiedActiveFilter: SavedTransactionFilter? {
        guard conditions?.isEmpty == false,
              let active = filters.first(where: { $0.id == activeFilterID }),
              SavedTransactionFilterPresentation.isModified(active, query: query) else { return nil }
        return active
    }

    /// What "Save Filter" would store. Empty while the list has no conditions.
    var currentConditionTexts: [String] {
        guard conditions != nil else { return ["Some conditions cannot be saved as a filter"] }
        return SavedTransactionFilterPresentation.conditionTexts(conditions, options: names, currency: currency)
    }

    var currentJoinText: String? {
        SavedTransactionFilterPresentation.joinText(conditionCount: conditions?.count ?? 0, join: join)
    }

    var hasCurrentConditions: Bool { query.hasStructuredConditions }

    var showsReplacementNotice: Bool { query.status != .all || hasCurrentConditions }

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
        status: TransactionStatusFilter = .all,
        activeFilterID: String? = nil,
        defaultFilterStore: (any SpendingDefaultFilterStore)? = nil,
        currency: BudgetCurrency = .usd,
        currentRevisions: @escaping () -> (filters: UInt64, latest: UInt64)? = { (0, 0) },
        loadNames: @escaping () async -> RuleEditorOptions? = { nil },
        onActiveFilterSaved: @escaping FilterHandler = { _ in },
        onApply: @escaping FilterHandler
    ) {
        self.mutationContext = mutationContext
        self.repository = repository
        self.query = TransactionFeedQuery(status: status, conditionsJoin: join, conditions: conditions)
        self.activeFilterID = activeFilterID
        self.defaultFilterStore = defaultFilterStore
        self.currency = currency
        self.currentRevisions = currentRevisions
        self.loadNames = loadNames
        self.onActiveFilterSaved = onActiveFilterSaved
        self.onApply = onApply
    }

    /// Only this sheet's opening can supply a revision. Pausing the task key
    /// during a write lets it catch up after the write returns its own copy.
    var loadRevision: UInt64? { isSaving ? nil : currentRevisions()?.filters }

    func load() async {
        guard !Task.isCancelled, let revision = loadRevision,
              loadState != .finished || changes.isStale(revision) else { return }
        let request = generation.begin()
        loadState = .loading
        errorMessage = nil
        statusMessage = nil
        do {
            let result = try await repository.refreshSavedTransactionFilters(budgetID: mutationContext.budgetID)
            guard generation.isCurrent(request, requiringNotCancelled: true), loadRevision == revision else { return }
            switch result {
            case .available(let filters):
                let names = await loadNames()
                guard generation.isCurrent(request, requiringNotCancelled: true), loadRevision == revision else { return }
                self.filters = filters.filter { !$0.tombstone }
                unavailableMessage = nil
                self.names = names
            case .unavailable(let message):
                filters = []
                unavailableMessage = message
                names = nil
            }
            changes.readStarting(latest: revision)
        } catch {
            guard generation.isCurrent(request, requiringNotCancelled: true), loadRevision == revision else { return }
            guard let reason = error.userFacingMessage else {
                // A newer cache read can supersede the sheet's first read.
                loadState = .unread
                return
            }
            errorMessage = reason
        }
        loadState = .finished
    }

    func cancel() {
        generation.begin()
        loadState = .finished
    }

    func apply(_ filter: SavedTransactionFilter) {
        guard filter.isSupported else { return }
        onApply(filter)
    }

    func saveCurrentConditions() async {
        guard canSaveCurrentConditions, let conditions else { return }
        let draft = SavedTransactionFilterDraft(
            name: nameDraft.trimmingCharacters(in: .whitespacesAndNewlines), conditions: conditions, join: join
        )
        let setsDefault = setsCreatedFilterAsDefault
        switch await write(fallback: "The filter was not saved. Try again.", {
            try await repository.createSavedTransactionFilter(context: mutationContext, draft: draft)
        }) {
        case .saved:
            nameDraft = ""
            setsCreatedFilterAsDefault = false
            // Names are unique among live filters.
            guard let created = filters.first(where: { $0.name == draft.name }) else {
                if setsDefault { statusMessage = "Saved. Reopen this list to set it as the default." }
                return
            }
            if setsDefault { setDefault(created) }
            activate(created)
        case .refused(let message): errorMessage = message
        case .abandoned: break
        }
    }

    /// Saves the list's changed conditions over the filter they came from.
    func updateActiveFilter() async {
        guard !isSaving, let filter = modifiedActiveFilter, let conditions else { return }
        if case .refused(let message) = await save(conditions, join: join, over: filter) { errorMessage = message }
    }

    // MARK: - Spending's default

    var offersDefaultFilter: Bool { defaultFilterStore != nil }

    func isDefault(_ filter: SavedTransactionFilter) -> Bool {
        defaultFilterStore?.defaultSpendingFilterID(budgetID: budgetID) == filter.id
    }

    /// Changes only what Spending opens with, never what the list shows now.
    func setDefault(_ filter: SavedTransactionFilter) {
        guard filter.isSupported else { return }
        defaultFilterStore?.setDefaultSpendingFilterID(filter.id, budgetID: budgetID)
    }

    func removeDefault() {
        defaultFilterStore?.setDefaultSpendingFilterID(nil, budgetID: budgetID)
    }

    /// What marks the row of the filter Spending is showing. Nil for the others and on an account's list.
    func activeText(of filter: SavedTransactionFilter) -> String? {
        guard offersDefaultFilter, hasCurrentConditions, filter.id == activeFilterID else { return nil }
        let isModified = query.status != .all || SavedTransactionFilterPresentation.isModified(filter, query: query)
        return isModified ? "Filtering now (modified)" : "Filtering now"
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
        let join = RuleConditionJoin(rawValue: edit.workflow.conditionsJoin.rawValue) ?? .and
        switch await save(conditions, join: join, over: edit.filter) {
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
        switch await write(fallback: "The filter was not deleted. Try again.", {
            try await repository.deleteSavedTransactionFilter(context: mutationContext, filterID: filter.id)
        }) {
        case .saved: if isDefault(filter) { removeDefault() }
        case .refused(let message): errorMessage = message
        case .abandoned: break
        }
    }

    /// The list now shows this filter as it was just saved.
    private func activate(_ filter: SavedTransactionFilter) {
        activeFilterID = filter.id
        query = query.replacingConditions(join: filter.queryJoin ?? .and, conditions: filter.queryConditions ?? [])
        onActiveFilterSaved(filter)
    }

    // MARK: - Writes

    private enum WriteOutcome {
        case saved
        case refused(String)
        /// Cancelled, or the budget session it was made for is gone.
        case abandoned
    }

    private func save(
        _ conditions: [RuleCondition],
        join: RuleConditionJoin,
        over filter: SavedTransactionFilter
    ) async -> WriteOutcome {
        let update = SavedTransactionFilterUpdate(
            filterID: filter.id, name: filter.name, conditions: conditions, join: join
        )
        let outcome = await write(fallback: "The filter was not changed. Try again.") {
            try await repository.updateSavedTransactionFilter(context: mutationContext, update: update)
        }
        if case .saved = outcome, filter.id == activeFilterID,
           let saved = filters.first(where: { $0.id == filter.id }) {
            activate(saved)
        }
        return outcome
    }

    private func write(
        fallback: String,
        _ operation: () async throws -> SavedTransactionFilterMutationResult
    ) async -> WriteOutcome {
        let request = generation.begin()
        let latestAtStart = currentRevisions()?.latest
        isSaving = true
        errorMessage = nil
        defer {
            isSaving = false
            if generation.isCurrent(request, requiringNotCancelled: false) { loadState = .finished }
        }
        do {
            let result = try await operation()
            guard generation.isCurrent(request, requiringNotCancelled: false), result.sessionCurrent else { return .abandoned }
            if result.changed, result.filters != nil, let latestAtStart, let latest = currentRevisions()?.latest {
                changes.ownWriteReturnedFreshValue(latestAtStart: latestAtStart, latest: latest)
            }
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
