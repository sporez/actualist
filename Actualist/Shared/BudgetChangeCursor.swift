import Foundation

/// How far one screen's copy of store data follows the store's change signal
/// (`CacheCoherenceWorkflows.revisions`). A screen refetches once for each
/// newer change to a cache it copies, and never for a change that a read it
/// started, or the value its own write returned, already covers.
struct BudgetChangeCursor: Equatable, Sendable {
    private(set) var shownRevision: UInt64 = 0

    /// Whether a change at `revision` (from `BudgetChangeRevisions.revision`)
    /// is newer than the copy. Nil, another budget, never is.
    func isStale(_ revision: UInt64?) -> Bool {
        guard let revision else { return false }
        return revision > shownRevision
    }

    /// A read that starts now reflects every change published so far, since a
    /// change is published only after its messages are in SQLite.
    mutating func readStarting(latest: UInt64) {
        shownRevision = max(shownRevision, latest)
    }

    /// A write returned a fresh value it read after its own change was
    /// published. `latestAtStart` and `latest` are the published revisions
    /// before the write and now. When only the write's own change was
    /// published meanwhile, the value covers it; after any other change the
    /// screen still refetches once.
    mutating func ownWriteReturnedFreshValue(latestAtStart: UInt64, latest: UInt64) {
        guard latest <= latestAtStart &+ 1 else { return }
        readStarting(latest: latest)
    }
}
