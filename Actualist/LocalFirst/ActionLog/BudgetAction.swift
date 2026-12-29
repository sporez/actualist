import Foundation

/// A money-flow gesture recorded in the local-only `actualist_action_log`
/// table. One user gesture is one row (a multi-leg move is one row), never one
/// CRDT message. The table lives inside the imported budget SQLite, is wiped on
/// reimport, and must never be synced, logged, or exported.
enum BudgetActionKind: String, Codable, Sendable {
    case assign
    case move
    case template
    case createTransaction
    case editTransaction
    case deleteTransaction
    case categorize
    case payee
    case rule
    case account
    case carryover
    case learningPref
    case transactionMetadata
    case transactionBatch
    case transactionDuplicate
    case transactionMerge
    case reconciliation
}

enum BudgetActionStatus: String, Codable, Sendable {
    case applied
    case undone
    case blocked
    case expired
}

enum BudgetActionSource: String, Codable, Sendable {
    case ui
    case shortcuts
    case watch
    /// Written by background schedule advancement. Visible in History, but not a
    /// user gesture: it is never undoable and takes no slot in the undo order.
    case automatic
}

/// Nil category means To Budget.
struct BudgetMoveLeg: Codable, Equatable, Sendable {
    var fromCategoryID: String?
    var toCategoryID: String?
    var amount: Int
}

/// Assign facts shared by the display summary and the undo inverse: under LIFO
/// undo the last assignment is still at `after`, so undo writes `before`.
struct AssignBudgetAction: Codable, Equatable, Sendable {
    var month: String
    var categoryID: String
    var before: Int
    var after: Int
}

/// Display summary of a move gesture (one gesture, N legs).
struct MoveBudgetAction: Codable, Equatable, Sendable {
    var month: String
    var legs: [BudgetMoveLeg]
}

/// One category's resulting assignment produced by the template engine; the
/// forward write path pairs it with the live before-value to form a
/// `BudgetTemplateAssignmentFact`.
struct BudgetTemplateAssignment: Equatable, Sendable {
    var categoryID: String
    var amount: Int
}

/// One category's assignment inside a template apply.
struct BudgetTemplateAssignmentFact: Codable, Equatable, Sendable {
    var categoryID: String
    var before: Int
    var after: Int
}

/// What one template apply wrote to one category's budget row: its amount, and
/// its `goal` and `long_goal` cells. Nil means the apply did not write that
/// part (an orphan-goal clear writes no amount; a table without a `goal`
/// column gets no goal).
struct BudgetTemplateCellWrite: Equatable, Sendable {
    var categoryID: String
    var amount: Int?
    var goal: BudgetGoalCells?
}

struct BudgetCellChange<Value: Codable & Equatable & Sendable>: Codable, Equatable, Sendable {
    var before: Value
    var after: Value
}

/// A `BudgetTemplateCellWrite` with the live values it replaced.
struct BudgetTemplateCellFact: Codable, Equatable, Sendable {
    var categoryID: String
    var amount: BudgetCellChange<Int>?
    var goal: BudgetCellChange<BudgetGoalCells>?
}

/// A template apply is a batch of assignments. `entries` are the categories
/// whose amount it changed, for the History summary and the undo review.
/// `cells` is every cell the apply wrote, which the undo writes back as
/// Actual's undo does; entries recorded before it existed have none and undo
/// the amounts in `entries` only.
struct TemplateBudgetAction: Codable, Equatable, Sendable {
    var month: String
    var mode: BudgetTemplateApplicationMode
    var entries: [BudgetTemplateAssignmentFact]
    var cells: [BudgetTemplateCellFact]? = nil
}

/// Display-ready gesture facts. Amounts are Actual minor units. Kept typed and
/// separate from the inverse so later action kinds can diverge (transaction
/// graphs, payee edits) without a schema change.
enum BudgetActionSummary: Equatable, Sendable {
    case assign(AssignBudgetAction)
    case move(MoveBudgetAction)
    case template(TemplateBudgetAction)
    case createTransaction(TransactionBudgetAction)
    case editTransaction(EditTransactionBudgetAction)
    case deleteTransaction(TransactionBudgetAction)
    case categorize(CategorizeBudgetAction)
    case payee(PayeeBudgetAction)
    case rule(RuleBudgetAction)
    case account(AccountBudgetAction)
    case carryover(CarryoverBudgetAction)
    case learningPref(LearningPrefBudgetAction)
    case transactionMetadata(TransactionMetadataBudgetAction)
    case transactionBatch(TransactionBatchBudgetAction)
    case transactionDuplicate(TransactionDuplicateBudgetAction)
    case transactionMerge(TransactionMergeBudgetAction)
    case reconciliation(ReconciliationBudgetAction)
}

/// A persisted money-flow gesture, decoded from `actualist_action_log`.
struct BudgetActionRecord: Equatable, Sendable {
    var id: String
    var createdAt: Date
    var kind: BudgetActionKind
    var status: BudgetActionStatus
    var month: String?
    var summary: BudgetActionSummary
    var inverse: BudgetActionInverse
    var affectedCategoryIDs: [String]
    var forwardTimestampStart: String?
    var forwardTimestampEnd: String?
    var source: BudgetActionSource
    /// Identity of the budget table and conversion revision when this action
    /// was committed. Nil is retained for legacy rows and is never sufficient
    /// to undo a budget-table action.
    var modeIdentity: BudgetModeIdentity? = nil
    /// Nil for an action without transactions, and for rows recorded before it was kept.
    var lockBaseline: TransactionLockBaseline? = nil
}

extension BudgetActionSummary: Codable {
    private enum CodingKeys: String, CodingKey {
        case type
        case payload
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let payload = try container.nestedContainer(keyedBy: CodingKeys.self, forKey: .payload)
        switch try container.decode(BudgetActionKind.self, forKey: .type) {
        case .assign:
            self = .assign(try payload.decode(AssignBudgetAction.self, forKey: .payload))
        case .move:
            self = .move(try payload.decode(MoveBudgetAction.self, forKey: .payload))
        case .template:
            self = .template(try payload.decode(TemplateBudgetAction.self, forKey: .payload))
        case .createTransaction:
            self = .createTransaction(try payload.decode(TransactionBudgetAction.self, forKey: .payload))
        case .editTransaction:
            self = .editTransaction(try payload.decode(EditTransactionBudgetAction.self, forKey: .payload))
        case .deleteTransaction:
            self = .deleteTransaction(try payload.decode(TransactionBudgetAction.self, forKey: .payload))
        case .categorize:
            self = .categorize(try payload.decode(CategorizeBudgetAction.self, forKey: .payload))
        case .payee:
            self = .payee(try payload.decode(PayeeBudgetAction.self, forKey: .payload))
        case .rule:
            self = .rule(try payload.decode(RuleBudgetAction.self, forKey: .payload))
        case .account:
            self = .account(try payload.decode(AccountBudgetAction.self, forKey: .payload))
        case .carryover:
            self = .carryover(try payload.decode(CarryoverBudgetAction.self, forKey: .payload))
        case .learningPref:
            self = .learningPref(try payload.decode(LearningPrefBudgetAction.self, forKey: .payload))
        case .transactionMetadata:
            self = .transactionMetadata(try payload.decode(TransactionMetadataBudgetAction.self, forKey: .payload))
        case .transactionBatch:
            self = .transactionBatch(try payload.decode(TransactionBatchBudgetAction.self, forKey: .payload))
        case .transactionDuplicate:
            self = .transactionDuplicate(try payload.decode(TransactionDuplicateBudgetAction.self, forKey: .payload))
        case .transactionMerge:
            self = .transactionMerge(try payload.decode(TransactionMergeBudgetAction.self, forKey: .payload))
        case .reconciliation:
            self = .reconciliation(try payload.decode(ReconciliationBudgetAction.self, forKey: .payload))
        }
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        var payload = container.nestedContainer(keyedBy: CodingKeys.self, forKey: .payload)
        switch self {
        case .assign(let assign):
            try container.encode(BudgetActionKind.assign, forKey: .type)
            try payload.encode(assign, forKey: .payload)
        case .move(let move):
            try container.encode(BudgetActionKind.move, forKey: .type)
            try payload.encode(move, forKey: .payload)
        case .template(let template):
            try container.encode(BudgetActionKind.template, forKey: .type)
            try payload.encode(template, forKey: .payload)
        case .createTransaction(let create):
            try container.encode(BudgetActionKind.createTransaction, forKey: .type)
            try payload.encode(create, forKey: .payload)
        case .editTransaction(let edit):
            try container.encode(BudgetActionKind.editTransaction, forKey: .type)
            try payload.encode(edit, forKey: .payload)
        case .deleteTransaction(let delete):
            try container.encode(BudgetActionKind.deleteTransaction, forKey: .type)
            try payload.encode(delete, forKey: .payload)
        case .categorize(let categorize):
            try container.encode(BudgetActionKind.categorize, forKey: .type)
            try payload.encode(categorize, forKey: .payload)
        case .payee(let payee):
            try container.encode(BudgetActionKind.payee, forKey: .type)
            try payload.encode(payee, forKey: .payload)
        case .rule(let rule):
            try container.encode(BudgetActionKind.rule, forKey: .type)
            try payload.encode(rule, forKey: .payload)
        case .account(let account):
            try container.encode(BudgetActionKind.account, forKey: .type)
            try payload.encode(account, forKey: .payload)
        case .carryover(let carryover):
            try container.encode(BudgetActionKind.carryover, forKey: .type)
            try payload.encode(carryover, forKey: .payload)
        case .learningPref(let learning):
            try container.encode(BudgetActionKind.learningPref, forKey: .type)
            try payload.encode(learning, forKey: .payload)
        case .transactionMetadata(let metadata):
            try container.encode(BudgetActionKind.transactionMetadata, forKey: .type)
            try payload.encode(metadata, forKey: .payload)
        case .transactionBatch(let batch):
            try container.encode(BudgetActionKind.transactionBatch, forKey: .type)
            try payload.encode(batch, forKey: .payload)
        case .transactionDuplicate(let duplicate):
            try container.encode(BudgetActionKind.transactionDuplicate, forKey: .type)
            try payload.encode(duplicate, forKey: .payload)
        case .transactionMerge(let merge):
            try container.encode(BudgetActionKind.transactionMerge, forKey: .type)
            try payload.encode(merge, forKey: .payload)
        case .reconciliation(let step):
            try container.encode(BudgetActionKind.reconciliation, forKey: .type)
            try payload.encode(step, forKey: .payload)
        }
    }
}
