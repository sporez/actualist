import Foundation
@testable import Actualist

extension SavedFilterCondition {
    /// Conditions as Actualist itself stores them.
    static func made(_ queries: [TransactionQueryCondition]) -> [Self] {
        queries.compactMap { Self($0) }
    }

    /// Conditions as another client stored them.
    static func stored(_ json: String) -> [Self] {
        SavedTransactionFilter.stored("stored", json).filterConditions ?? []
    }
}

extension SavedTransactionFilter {
    static func stored(_ id: String, _ json: String, join: String = "and", name: String? = nil) -> Self {
        project(id: id, name: name ?? id, rawConditionsJSON: json, conditionsOperation: join, tombstone: false)
    }

    /// A saved filter with these conditions, as Actualist would have stored it.
    static func saved(_ id: String, _ queries: [TransactionQueryCondition], join: TransactionQueryJoin = .and) -> Self {
        let json = try? RuleStoredJSON.text(SavedFilterCondition.made(queries).map(\.stored))
        return stored(id, json ?? "", join: join.rawValue)
    }
}

extension TransactionFilterWorkflow {
    convenience init(
        conditions: [TransactionQueryCondition],
        join: TransactionQueryJoin = .and,
        onApply: @escaping ([TransactionQueryCondition], TransactionQueryJoin) -> Void = { _, _ in }
    ) {
        self.init(TransactionFilterDraft(conditions: SavedFilterCondition.made(conditions), join: join)) { draft in
            onApply(draft.conditions.map(\.query), draft.join)
        }
    }

    func validatedQueries() -> [TransactionQueryCondition]? { validatedConditions()?.map(\.query) }
}

/// Accepted changes, without the question `TransactionFilterReplacement` may ask first.
extension AccountTransactionsViewModel {
    var activeSavedFilterID: String? { filterSelection.savedFilterID }

    func selectFilter(
        _ filter: TransactionStatusFilter, budgetID: String?, repository: any TransactionRepositoryProtocol
    ) async {
        await changeFilters(budgetID: budgetID, repository: repository) { $0.replace(with: .preset(filter)) }?.value
    }

    func selectSavedFilter(
        _ filter: SavedTransactionFilter, budgetID: String?, repository: any TransactionRepositoryProtocol
    ) async {
        await changeFilters(budgetID: budgetID, repository: repository) { $0.replace(with: .saved(filter)) }?.value
    }

    /// Conditions set under More Filters, or with an ID those of a saved filter.
    func applyStructuredConditions(
        _ conditions: [TransactionQueryCondition],
        join: TransactionQueryJoin,
        savedFilterID: String?,
        budgetID: String?,
        repository: any TransactionRepositoryProtocol
    ) async {
        await changeFilters(budgetID: budgetID, repository: repository) { filters in
            if let savedFilterID {
                filters.replace(with: .saved(.saved(savedFilterID, conditions, join: join)))
            } else {
                filters.apply(TransactionFilterDraft(conditions: SavedFilterCondition.made(conditions), join: join))
            }
        }?.value
    }
}

@MainActor
final class RecordingDefaultFilterStore: SpendingDefaultFilterStore {
    var filterID: String?
    private(set) var writes: [String?] = []

    func defaultSpendingFilterID(budgetID: String) -> String? { filterID }

    func setDefaultSpendingFilterID(_ filterID: String?, budgetID: String) {
        self.filterID = filterID
        writes.append(filterID)
    }
}

@MainActor
private final class ShownFilters {
    var selection = TransactionFilterSelection()
}

extension SavedTransactionFiltersCoordinator {
    /// Beside a list of its own, which follows what the sheet saves.
    convenience init(
        mutationContext: SavedTransactionFilterMutationContext,
        repository: any SavedTransactionFilterRepositoryProtocol,
        conditions: [TransactionQueryCondition],
        join: TransactionQueryJoin,
        activeFilterID: String? = nil,
        defaultFilterStore: (any SpendingDefaultFilterStore)? = nil,
        currentRevisions: @escaping () -> (filters: UInt64, latest: UInt64)? = { (0, 0) },
        onActiveFilterSaved: @escaping FilterHandler = { _ in },
        onDeleted: @escaping () -> Void = {},
        onSetDefault: @escaping FilterHandler = { _ in },
        onApply: @escaping FilterHandler
    ) {
        let shown = ShownFilters()
        if let activeFilterID {
            shown.selection.replace(with: .saved(.saved(activeFilterID, conditions, join: join)))
        } else {
            shown.selection.apply(TransactionFilterDraft(conditions: SavedFilterCondition.made(conditions), join: join))
        }
        self.init(
            mutationContext: mutationContext,
            repository: repository,
            filters: { shown.selection },
            defaultFilterStore: defaultFilterStore,
            currentRevisions: currentRevisions,
            onSaved: { filter in
                shown.selection.replace(with: .saved(filter))
                onActiveFilterSaved(filter)
            },
            onDeleted: onDeleted,
            onSetDefault: onSetDefault,
            onApply: onApply
        )
    }
}
