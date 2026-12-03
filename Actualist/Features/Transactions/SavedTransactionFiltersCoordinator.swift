import Observation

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

    private let mutationContext: SavedTransactionFilterMutationContext
    private let repository: any SavedTransactionFilterRepositoryProtocol
    private let conditions: [RuleCondition]?
    private let join: RuleConditionJoin
    private let onApply: ApplyHandler
    @ObservationIgnored private var generation = OperationGeneration()

    var currentConditionsSummary: String {
        guard let conditions else { return "Some conditions cannot be saved as a filter" }
        return "\(conditions.count) condition\(conditions.count == 1 ? "" : "s") · \(join.rawValue.uppercased())"
    }

    var canSaveCurrentConditions: Bool { conditions?.isEmpty == false && !isSaving }

    init(
        mutationContext: SavedTransactionFilterMutationContext,
        repository: any SavedTransactionFilterRepositoryProtocol,
        conditions: [TransactionQueryCondition],
        join: TransactionQueryJoin,
        onApply: @escaping ApplyHandler
    ) {
        self.mutationContext = mutationContext
        self.repository = repository
        let decodedConditions = conditions.compactMap(RuleCondition.init(savedQueryCondition:))
        self.conditions = decodedConditions.count == conditions.count ? decodedConditions : nil
        self.join = RuleConditionJoin(rawValue: join.rawValue) ?? .and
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
        guard !isSaving, let conditions, !conditions.isEmpty else { return }
        let request = generation.begin()
        isLoading = false
        isSaving = true
        errorMessage = nil
        defer { isSaving = false }
        do {
            let result = try await repository.createSavedTransactionFilter(
                context: mutationContext,
                draft: SavedTransactionFilterDraft(
                    name: nameDraft.trimmingCharacters(in: .whitespacesAndNewlines),
                    conditions: conditions,
                    join: join
                )
            )
            guard generation.isCurrent(request, requiringNotCancelled: false), result.sessionCurrent else { return }
            acceptMutationResult(result)
            nameDraft = ""
        } catch is CancellationError {
            return
        } catch {
            guard generation.isCurrent(request, requiringNotCancelled: false), !error.isCancellation else { return }
            errorMessage = error.sanitizedMessage(fallback: "The filter was not saved. Try again.")
        }
    }

    func beginRename(_ filter: SavedTransactionFilter) {
        guard filter.isSupported else { return }
        filterBeingRenamed = filter
        nameDraft = filter.name
        errorMessage = nil
    }

    func cancelRename() {
        filterBeingRenamed = nil
        errorMessage = nil
    }

    func confirmRename() async {
        guard let filter = filterBeingRenamed, !isSaving else { return }
        let request = generation.begin()
        isLoading = false
        isSaving = true
        errorMessage = nil
        defer { isSaving = false }
        do {
            let result = try await repository.updateSavedTransactionFilter(
                context: mutationContext,
                update: SavedTransactionFilterUpdate(
                    filterID: filter.id,
                    name: nameDraft.trimmingCharacters(in: .whitespacesAndNewlines),
                    conditions: nil,
                    join: nil
                )
            )
            guard generation.isCurrent(request, requiringNotCancelled: false), result.sessionCurrent else { return }
            acceptMutationResult(result)
            filterBeingRenamed = nil
        } catch is CancellationError {
            return
        } catch {
            guard generation.isCurrent(request, requiringNotCancelled: false), !error.isCancellation else { return }
            errorMessage = error.sanitizedMessage(fallback: "The filter was not renamed. Try again.")
            filterBeingRenamed = filter
        }
    }

    func requestDelete(_ filter: SavedTransactionFilter) {
        filterBeingDeleted = filter
    }

    func cancelDelete() {
        filterBeingDeleted = nil
    }

    func confirmDelete() async {
        guard let filter = filterBeingDeleted, !isSaving else { return }
        filterBeingDeleted = nil
        let request = generation.begin()
        isLoading = false
        isSaving = true
        errorMessage = nil
        defer { isSaving = false }
        do {
            let result = try await repository.deleteSavedTransactionFilter(
                context: mutationContext,
                filterID: filter.id
            )
            guard generation.isCurrent(request, requiringNotCancelled: false), result.sessionCurrent else { return }
            acceptMutationResult(result)
        } catch is CancellationError {
            return
        } catch {
            guard generation.isCurrent(request, requiringNotCancelled: false), !error.isCancellation else { return }
            errorMessage = error.sanitizedMessage(fallback: "The filter was not deleted. Try again.")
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
