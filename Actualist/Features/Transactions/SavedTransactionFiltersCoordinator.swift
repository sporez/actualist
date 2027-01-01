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
    /// What the list shows now. It can change while the sheet is open or a write waits.
    private let shown: () -> TransactionFilterSelection
    /// Spending's default filter; nil for an account's list, which has none.
    private let defaultFilterStore: (any SpendingDefaultFilterStore)?
    private let currency: BudgetCurrency
    private let currentRevisions: () -> (filters: UInt64, latest: UInt64)?
    @ObservationIgnored private var changes = BudgetChangeCursor()
    private let loadNames: () async -> RuleEditorOptions?
    private let onApply: FilterHandler
    private let onSetDefault: FilterHandler
    /// The list shows this filter from now on, as it was just saved.
    private let onSaved: FilterHandler
    private let onDeleted: () -> Void
    @ObservationIgnored private var generation = OperationGeneration()

    var budgetID: String { mutationContext.budgetID }

    /// The saved filter the list came from, once its conditions were changed there and can be saved over it.
    var modifiedActiveFilter: SavedTransactionFilter? {
        guard let active = filters.first(where: { $0.id == shown().savedFilterID }), active.isSupported,
              shown().isUnsaved(comparedWith: .live(active)) else { return nil }
        return active
    }

    /// What a save stores: a quick filter as its conditions. Nil with the Uncategorized scope, for which
    /// no saved condition selects the same rows. The conditions are never saved without it.
    private var savable: TransactionFilterDraft? {
        let draft = shown().draft
        return draft.isUncategorized ? nil : draft
    }

    /// Why the list's filter cannot be saved. Nil when it can, or when there is none.
    var unsavableText: String? {
        savable == nil ? "Uncategorized can't be saved in a filter. Remove it in More Filters first." : nil
    }

    /// What "Save Filter" would store. Empty while the list has no conditions.
    var currentConditionTexts: [String] {
        SavedTransactionFilterPresentation.conditionTexts(
            savable?.conditions.compactMap(\.rule), options: names, currency: currency
        )
    }

    var currentJoinText: String? {
        SavedTransactionFilterPresentation.joinText(
            conditionCount: savable?.conditions.count ?? 0, join: savable?.join ?? .and
        )
    }

    var hasCurrentConditions: Bool { savable?.conditions.isEmpty == false }

    var showsReplacementNotice: Bool { !shown().isEmpty }

    var canSaveCurrentConditions: Bool {
        hasCurrentConditions && !isSaving
            && !nameDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func conditionTexts(of filter: SavedTransactionFilter) -> [String] {
        SavedTransactionFilterPresentation.conditionTexts(filter.conditions, options: names, currency: currency)
    }

    func joinText(of filter: SavedTransactionFilter) -> String? {
        SavedTransactionFilterPresentation.joinText(
            conditionCount: filter.conditions?.count ?? 0,
            join: filter.conditionsOperation.flatMap(TransactionQueryJoin.init(rawValue:)) ?? .and
        )
    }

    init(
        mutationContext: SavedTransactionFilterMutationContext,
        repository: any SavedTransactionFilterRepositoryProtocol,
        filters: @escaping () -> TransactionFilterSelection,
        defaultFilterStore: (any SpendingDefaultFilterStore)? = nil,
        currency: BudgetCurrency = .usd,
        currentRevisions: @escaping () -> (filters: UInt64, latest: UInt64)? = { (0, 0) },
        loadNames: @escaping () async -> RuleEditorOptions? = { nil },
        onSaved: @escaping FilterHandler = { _ in },
        onDeleted: @escaping () -> Void = {},
        onSetDefault: @escaping FilterHandler = { _ in },
        onApply: @escaping FilterHandler
    ) {
        self.mutationContext = mutationContext
        self.repository = repository
        shown = filters
        self.defaultFilterStore = defaultFilterStore
        self.currency = currency
        self.currentRevisions = currentRevisions
        self.loadNames = loadNames
        self.onSaved = onSaved
        self.onDeleted = onDeleted
        self.onSetDefault = onSetDefault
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
        guard canSaveCurrentConditions, let savable else { return }
        let draft = SavedTransactionFilterDraft(
            name: nameDraft.trimmingCharacters(in: .whitespacesAndNewlines),
            conditions: savable.conditions, join: savable.join
        )
        let setsDefault = setsCreatedFilterAsDefault
        let start = Start(self)
        switch await write(fallback: "The filter was not saved. Try again.", {
            try await repository.createSavedTransactionFilter(context: mutationContext, draft: draft)
        }) {
        case .saved(let created):
            nameDraft = ""
            setsCreatedFilterAsDefault = false
            guard let created else {
                if setsDefault { statusMessage = "Saved. Reopen this list to set it as the default." }
                return
            }
            // Actual also saves conditions its query fails on. They cannot be a default or show a list.
            if let reason = SavedTransactionFilterPresentation.unusableText(created) {
                statusMessage = "Saved. \(reason)."
                return
            }
            guard start.listIsUnchanged(self) else { return }
            if setsDefault, start.defaultFilterID == defaultFilterID {
                defaultFilterStore?.setDefaultSpendingFilterID(created.id, budgetID: budgetID)
            }
            onSaved(created)
        case .refused(let message): errorMessage = message
        case .abandoned: break
        }
    }

    /// Saves the list's changed conditions over the filter they came from.
    func updateActiveFilter() async {
        guard !isSaving, let filter = modifiedActiveFilter, let savable else { return }
        if case .refused(let message) = await save(savable.conditions, join: savable.join, over: filter, listFollows: true) {
            errorMessage = message
        }
    }

    /// What a write started from. Afterwards it may change the list or the default only if nobody else
    /// has meanwhile. The filter stays saved either way.
    private struct Start {
        let listRevision: UInt64
        let defaultFilterID: String?

        @MainActor
        init(_ coordinator: SavedTransactionFiltersCoordinator) {
            listRevision = coordinator.shown().revision
            defaultFilterID = coordinator.defaultFilterID
        }

        @MainActor
        func listIsUnchanged(_ coordinator: SavedTransactionFiltersCoordinator) -> Bool {
            coordinator.shown().revision == listRevision && coordinator.currentRevisions() != nil
        }
    }

    // MARK: - Spending's default

    var offersDefaultFilter: Bool { defaultFilterStore != nil }

    private var defaultFilterID: String? { defaultFilterStore?.defaultSpendingFilterID(budgetID: budgetID) }

    func isDefault(_ filter: SavedTransactionFilter) -> Bool { defaultFilterID == filter.id }

    /// Makes the filter what Spending opens with and applies it now, once the list may be replaced. A
    /// sheet left from an earlier opening of the budget does nothing.
    func setDefault(_ filter: SavedTransactionFilter) {
        guard offersDefaultFilter, filter.isSupported, currentRevisions() != nil else { return }
        onSetDefault(filter)
    }

    /// Changes only what Spending opens with, never what the list shows now.
    func removeDefault() {
        defaultFilterStore?.setDefaultSpendingFilterID(nil, budgetID: budgetID)
    }

    /// What marks the row of the filter Spending is showing. Nil for the others and on an account's list.
    func activeText(of filter: SavedTransactionFilter) -> String? {
        guard offersDefaultFilter, filter.id == shown().savedFilterID else { return nil }
        return shown().isUnsaved(comparedWith: .live(filter)) ? "Filtering now (modified)" : "Filtering now"
    }

    // MARK: - Edit

    func beginEdit(_ filter: SavedTransactionFilter) {
        guard filter.isSupported, let draft = TransactionFilterDraft(filter) else { return }
        errorMessage = nil
        filterBeingEdited = SavedTransactionFilterEdit(
            filter: filter,
            workflow: TransactionFilterWorkflow(draft, currency: currency)
        )
    }

    func endEdit() {
        filterBeingEdited = nil
    }

    /// Writes the edited conditions over the saved filter. A refusal shows in the editor, which stays
    /// open. The list follows only when it showed the filter as it was saved.
    func confirmEdit(_ edit: SavedTransactionFilterEdit) async -> Bool {
        guard !isSaving, let edited = edit.workflow.validatedConditions() else { return false }
        let listFollows = shown().isShowing(.saved(edit.filter), comparedWith: lookup(edit.filter.id))
        switch await save(edited, join: edit.workflow.conditionsJoin, over: edit.filter, listFollows: listFollows) {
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
        case .saved: onDeleted()
        case .refused(let message): errorMessage = message
        case .abandoned: break
        }
    }

    private func lookup(_ id: String) -> SavedTransactionFilterLookup {
        filters.first { $0.id == id }.map(SavedTransactionFilterLookup.live) ?? .missing
    }

    // MARK: - Writes

    private enum WriteOutcome {
        /// With the filter as read after the write. Nil when that read failed: the copy in `filters` is
        /// the one from before.
        case saved(SavedTransactionFilter?)
        case refused(String)
        /// Cancelled, or the budget session it was made for is gone.
        case abandoned
    }

    private func save(
        _ conditions: [SavedFilterCondition],
        join: TransactionQueryJoin,
        over filter: SavedTransactionFilter,
        listFollows: Bool
    ) async -> WriteOutcome {
        let update = SavedTransactionFilterUpdate(
            filterID: filter.id, name: nil, conditions: conditions, join: join
        )
        let start = Start(self)
        let outcome = await write(fallback: "The filter was not changed. Try again.") {
            try await repository.updateSavedTransactionFilter(context: mutationContext, update: update)
        }
        if case .saved(let saved?) = outcome, listFollows, start.listIsUnchanged(self) { onSaved(saved) }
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
            // Closing the sheet does not take back a committed write.
            guard result.sessionCurrent else { return .abandoned }
            if result.changed, result.filters != nil, let latestAtStart, let latest = currentRevisions()?.latest {
                changes.ownWriteReturnedFreshValue(latestAtStart: latestAtStart, latest: latest)
            }
            acceptMutationResult(result)
            return .saved(result.filters?.first { $0.id == result.filterID && !$0.tombstone })
        } catch {
            guard !error.isCancellation else { return .abandoned }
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
