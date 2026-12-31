import Foundation

/// What filters one transaction list: a status, conditions as they are stored, and the saved filter
/// they came from. The search and the account are not part of it.
struct TransactionFilterSelection: Hashable, Sendable {
    private(set) var status: TransactionStatusFilter = .all
    private(set) var conditions: [SavedFilterCondition] = []
    private(set) var join: TransactionQueryJoin = .and
    /// The saved filter the conditions came from, kept while they are edited.
    private(set) var savedFilterID: String?

    init() {}

    /// A saved filter, in place of everything else. Nil for one Actualist cannot run.
    init?(_ filter: SavedTransactionFilter) {
        guard let conditions = filter.filterConditions, let join = filter.queryJoin else { return nil }
        self.conditions = conditions
        self.join = join
        savedFilterID = filter.id
    }

    /// Decides only which rows the list shows. It drops repeated conditions and their order, so
    /// nothing that saves or compares conditions may start from it.
    var query: TransactionFeedQuery {
        TransactionFeedQuery(status: status, conditionsJoin: join, conditions: conditions.map(\.query))
    }

    func replacingStatus(_ status: TransactionStatusFilter) -> Self {
        var selection = self
        selection.status = status
        return selection
    }

    func replacingConditions(
        _ conditions: [SavedFilterCondition], join: TransactionQueryJoin, savedFilterID: String?
    ) -> Self {
        var selection = self
        selection.conditions = conditions
        selection.join = join
        selection.savedFilterID = conditions.isEmpty ? nil : savedFilterID
        return selection
    }
}
