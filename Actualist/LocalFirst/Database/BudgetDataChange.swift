/// Which tables of the budget a write, an undo or a sync changed, so a cache
/// that reads one of them can tell it is stale.
struct BudgetDataChange: Hashable, Sendable {
    enum Scope: Hashable, Sendable {
        /// `tables` is complete.
        case tables
        /// Anything may have changed, whatever `tables` names.
        case wholeBudget
    }

    /// Lowercased, as SQLite compares table names. An `actualist_` table is
    /// named when something outside the commit reads it: `actualist_action_log`,
    /// `actualist_pending_new_transactions` and
    /// `actualist_schedule_auto_post_refusals`. The message log, the outbox and
    /// the merkle clock change with every write and are left out.
    private(set) var tables: Set<String>
    private(set) var scope: Scope
    /// Accounts whose transaction feed the refresh reads even when no screen
    /// has loaded it yet, so the account a write named opens fresh. A hint,
    /// never a filter: every other loaded feed refreshes too.
    private(set) var accountIDs: Set<String> = []

    static let none = Self(tables: [], scope: .tables)
    static let wholeBudget = Self(tables: [], scope: .wholeBudget)

    /// Nothing changed, so no cache is stale.
    var isEmpty: Bool { tables.isEmpty && scope == .tables }

    mutating func insert(table: String) {
        tables.insert(table.lowercased())
    }

    mutating func formUnion(_ other: Self) {
        tables.formUnion(other.tables)
        accountIDs.formUnion(other.accountIDs)
        if other.scope == .wholeBudget { scope = .wholeBudget }
    }

    func adding(accountIDs ids: some Sequence<String>) -> Self {
        var result = self
        result.accountIDs.formUnion(ids)
        return result
    }

    func union(_ other: Self) -> Self {
        var result = self
        result.formUnion(other)
        return result
    }
}

/// What one local commit did: the plan's own outcome, the messages applied and
/// the tables they changed. A commit with nothing to write reports no change.
struct LocalCommitResult<Outcome: Sendable>: Sendable {
    let outcome: Outcome
    let appliedCount: Int
    let change: BudgetDataChange
}
