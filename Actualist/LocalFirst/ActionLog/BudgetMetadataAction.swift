import Foundation

/// Diagnostics may publish count and age, never names or amounts.
struct ActionLogDiagnosticSnapshot: Equatable, Sendable {
    var count: Int
    var newestCreatedAt: Date?

    static let empty = ActionLogDiagnosticSnapshot(count: 0, newestCreatedAt: nil)
}

extension BudgetActionKind {
    /// Every money-flow row can be undone and takes one of the retained slots.
    /// Payee and category-learning rows do too when they recorded what they
    /// changed (`BudgetActionUndoOrder.takesSlot`). Other rows are only shown.
    var isMoneyFlow: Bool {
        switch self {
        case .assign, .move, .template,
                .createTransaction, .editTransaction, .deleteTransaction, .categorize,
                .transactionBatch, .transactionDuplicate, .transactionMerge, .reconciliation:
            true
        case .payee, .rule, .account, .carryover, .learningPref, .transactionMetadata:
            false
        }
    }

    static var moneyFlowRawValues: [String] {
        [
            assign.rawValue,
            move.rawValue,
            template.rawValue,
            createTransaction.rawValue,
            editTransaction.rawValue,
            deleteTransaction.rawValue,
            categorize.rawValue,
            transactionBatch.rawValue,
            transactionDuplicate.rawValue,
            transactionMerge.rawValue,
            reconciliation.rawValue
        ]
    }
}

enum PayeeBudgetOperation: String, Codable, Sendable {
    case create
    case rename
    case delete
    case merge
    case update
}

struct PayeeBudgetAction: Codable, Equatable, Sendable {
    var operation: PayeeBudgetOperation
    var names: [String]
    /// Every cell the action changed, on the inverse only. Nil on History rows
    /// recorded before payee undo existed, which cannot be undone.
    var changes: [PayeeCellChange]? = nil
}

enum RuleBudgetOperation: String, Codable, Sendable {
    case create
    case update
    case delete
}

struct RuleBudgetAction: Codable, Equatable, Sendable {
    var operation: RuleBudgetOperation
}

struct AccountBudgetAction: Codable, Equatable, Sendable {
    var name: String
    var offbudget: Bool
    // Existing History rows omit this field and represent account creation.
    var operation: AccountLifecycleOperation? = nil
}

struct CarryoverBudgetAction: Codable, Equatable, Sendable {
    var startMonth: String
    var after: Bool
    var categoryCount: Int
}

struct LearningPrefBudgetAction: Codable, Equatable, Sendable {
    var after: Bool
    /// The stored preference before and after, as in `PayeeBudgetAction.changes`.
    var changes: BudgetCellChange<String?>? = nil
}

struct TransactionMetadataBudgetAction: Codable, Equatable, Sendable {
    var month: String
    var payeeName: String?
    var notesChanged: Bool
    var clearedChanged: Bool
}

struct PayeeActionDescriptor: Equatable, Sendable {
    var operation: PayeeBudgetOperation
    var names: [String]
    var writes: [PayeeCellWrite]
}

struct RuleActionDescriptor: Equatable, Sendable {
    var operation: RuleBudgetOperation
}

struct AccountActionDescriptor: Equatable, Sendable {
    var name: String
    var offbudget: Bool
    var operation: AccountLifecycleOperation? = nil
}

struct CarryoverActionDescriptor: Equatable, Sendable {
    var startMonth: String
    var after: Bool
    var categoryCount: Int
}

struct LearningPrefActionDescriptor: Equatable, Sendable {
    var after: Bool
}

struct TransactionMetadataActionDescriptor: Equatable, Sendable {
    var month: String
    var payeeName: String?
    var notesChanged: Bool
    var clearedChanged: Bool
}
