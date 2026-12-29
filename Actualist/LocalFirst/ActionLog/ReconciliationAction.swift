import Foundation

/// One undoable step of a reconciliation. Done records the lock and then the date as two rows
/// of one commit, because Actual undoes them one at a time; Exit records the date and Unlock the
/// unlock.
enum ReconciliationBudgetOperation: String, Codable, Sendable {
    case lock
    case unlock
    case date
}

/// Display facts. `transactionCount` counts a split once.
struct ReconciliationBudgetAction: Codable, Equatable, Sendable {
    var operation: ReconciliationBudgetOperation
    var accountID: String
    var accountName: String
    var transactionCount: Int
}

struct ReconciliationActionInverse: Codable, Equatable, Sendable {
    var operation: ReconciliationBudgetOperation
    var accountID: String
    /// Every row the lock or unlock wrote, split children included.
    var transactionIDs: [String]
    /// Live split lines of those rows that the step did not write.
    var otherLineIDs: [String]
    /// What a relock would lock again: the rows of an unlock as it found them. Another change to one
    /// of them, such as clearing it off, means no reconciliation counted the row as it is now.
    var unlockedRows: [String: ReconciliationRowFacts]
    /// The stored `last_reconciled` text. Its `after` is what the account must still hold for the
    /// undo: a lock and an unlock do not write it, so theirs is the date they found.
    var lastReconciled: BudgetCellChange<String?>
}

struct ReconciliationRowFacts: Codable, Equatable, Sendable {
    var amount: Int?
    var cleared: Bool
}

struct ReconciliationActionDescriptor: Equatable, Sendable {
    var operation: ReconciliationBudgetOperation
    var accountID: String
    var accountName: String
    var transactionIDs: [String] = []
    var transactionCount = 0
    /// The date a `.date` step stores.
    var newDate: String?
}

/// What the undo of a reconciliation step compares with the recorded values.
struct ReconciliationLiveState: Equatable, Sendable {
    struct Row: Equatable, Sendable {
        var accountID: String
        var isLive: Bool
        var isLocked: Bool
        var facts: ReconciliationRowFacts
    }

    var accountIsLive = false
    var lastReconciled: String?
    /// The recorded rows; one that is gone has no entry.
    var rows: [String: Row] = [:]
    var otherLineIDs: [String] = []
}

/// A locked row's account and that account's stored reconciliation date (empty when there is none).
struct TransactionLock: Codable, Equatable, Sendable {
    var accountID: String
    var reconciledDate: String
}

/// The rows of an action that were locked when it was recorded. A row locked since, or locked under
/// another account or date, was reconciled by someone History does not know about.
struct TransactionLockBaseline: Codable, Equatable, Sendable {
    var locks: [String: TransactionLock] = [:]
}
