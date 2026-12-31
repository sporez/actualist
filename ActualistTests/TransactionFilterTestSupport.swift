import Foundation
@testable import Actualist

extension SavedFilterCondition {
    /// Conditions as Actualist itself stores them.
    static func made(_ queries: [TransactionQueryCondition]) -> [Self] {
        queries.compactMap { Self($0) }
    }

    /// Conditions as another client stored them.
    static func stored(_ json: String) -> [Self] {
        SavedTransactionFilter.project(
            id: "stored", name: "stored", rawConditionsJSON: json, conditionsOperation: "and", tombstone: false
        ).filterConditions ?? []
    }
}

extension TransactionFilterWorkflow {
    convenience init(
        conditions: [TransactionQueryCondition],
        join: TransactionQueryJoin = .and,
        onApply: @escaping ([TransactionQueryCondition], TransactionQueryJoin) -> Void = { _, _ in }
    ) {
        self.init(conditions: SavedFilterCondition.made(conditions), join: join) { onApply($0.map(\.query), $1) }
    }

    func validatedQueries() -> [TransactionQueryCondition]? { validatedConditions()?.map(\.query) }
}

extension AccountTransactionsViewModel {
    func applyStructuredConditions(
        _ conditions: [TransactionQueryCondition],
        join: TransactionQueryJoin,
        savedFilterID: String?,
        budgetID: String?,
        repository: any TransactionRepositoryProtocol
    ) async {
        await applyConditions(
            SavedFilterCondition.made(conditions), join: join, savedFilterID: savedFilterID,
            budgetID: budgetID, repository: repository
        )
    }
}

extension SavedTransactionFiltersCoordinator {
    convenience init(
        mutationContext: SavedTransactionFilterMutationContext,
        repository: any SavedTransactionFilterRepositoryProtocol,
        conditions: [TransactionQueryCondition],
        join: TransactionQueryJoin,
        activeFilterID: String? = nil,
        defaultFilterStore: (any SpendingDefaultFilterStore)? = nil,
        currentRevisions: @escaping () -> (filters: UInt64, latest: UInt64)? = { (0, 0) },
        onActiveFilterSaved: @escaping FilterHandler = { _ in },
        onApply: @escaping FilterHandler
    ) {
        self.init(
            mutationContext: mutationContext,
            repository: repository,
            filters: TransactionFilterSelection().replacingConditions(
                SavedFilterCondition.made(conditions), join: join, savedFilterID: activeFilterID
            ),
            defaultFilterStore: defaultFilterStore,
            currentRevisions: currentRevisions,
            onActiveFilterSaved: onActiveFilterSaved,
            onApply: onApply
        )
    }
}
