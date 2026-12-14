import Foundation

/// The store's change signal as screens read it: which published change last
/// touched each cache of the open budget. Revisions count up across budgets
/// and sessions, so a revision a screen saw for one budget never matches one
/// published for another.
struct BudgetChangeRevisions: Equatable, Sendable {
    /// The budget the revisions belong to; nil once its session closed.
    private(set) var budgetID: String?
    /// The newest revision published for any budget.
    private(set) var latest: UInt64 = 0
    private var byCache: [BudgetCache: UInt64] = [:]

    /// The newest change to `budgetID` that touched one of `caches`, 0 before
    /// any did, or nil when `budgetID` is not the published budget.
    func revision(of caches: Set<BudgetCache>, budgetID: String?) -> UInt64? {
        guard let budgetID, budgetID == self.budgetID else { return nil }
        return caches.compactMap { byCache[$0] }.max() ?? 0
    }

    mutating func publish(_ change: BudgetDataChange, budgetID: String) {
        latest &+= 1
        if budgetID != self.budgetID {
            self.budgetID = budgetID
            byCache = [:]
        }
        for cache in BudgetCache.stale(after: change) {
            byCache[cache] = latest
        }
    }

    mutating func closeSession() {
        budgetID = nil
        byCache = [:]
    }
}
