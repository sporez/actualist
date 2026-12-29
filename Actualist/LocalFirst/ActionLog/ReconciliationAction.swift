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
    /// The stored `last_reconciled` text. Its `after` is what the account must still hold for the
    /// undo: a lock and an unlock do not write it, so theirs is the date they found.
    var lastReconciled: BudgetCellChange<String?>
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
    var lastReconciled: String?
    /// Whether each recorded row is locked; a row that is gone has no entry.
    var isLocked: [String: Bool] = [:]
}

/// The rows of an action that were locked when it was recorded, each with its account's stored
/// reconciliation date (empty when there was none). A row locked since, or locked under another
/// date, was reconciled by someone History does not know about.
struct TransactionLockBaseline: Codable, Equatable, Sendable {
    var reconciledDates: [String: String] = [:]
}
