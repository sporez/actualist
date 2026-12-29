import Foundation

/// Typed undo plan for a move gesture. The undo re-interprets this against
/// current SQLite at undo time; it is never a stored CRDT draft. Under LIFO
/// undo nothing newer exists on these cells, so writing `previousBudgeted`
/// equals reversing `legs`; the legs are kept because later selective undo
/// (Model B) needs them.
struct MoveBudgetActionInverse: Codable, Equatable, Sendable {
    var month: String
    var legs: [BudgetMoveLeg]
    /// Category id → budgeted amount before the gesture. To Budget legs carry a
    /// nil category and need no entry; To Budget is derived, not a stored cell.
    var previousBudgeted: [String: Int]
}

/// Typed inverse captured inside the write transaction, never a bag of pending
/// message drafts.
enum BudgetActionInverse: Equatable, Sendable {
    case assign(AssignBudgetAction)
    case move(MoveBudgetActionInverse)
    case template(TemplateBudgetAction)
    case createTransaction(CreateTransactionInverse)
    case editTransaction(EditTransactionInverse)
    case deleteTransaction(DeleteTransactionInverse)
    case categorize(CategorizeTransactionInverse)
    case payee(PayeeBudgetAction)
    case rule(RuleBudgetAction)
    case account(AccountBudgetAction)
    case carryover(CarryoverBudgetAction)
    case learningPref(LearningPrefBudgetAction)
    case transactionMetadata(TransactionMetadataBudgetAction)
    case transactionBatch(TransactionBatchTransactionInverse)
    case transactionDuplicate(TransactionDuplicateTransactionInverse)
    case transactionMerge(TransactionMergeTransactionInverse)
    case reconciliation(ReconciliationActionInverse)
}

extension BudgetActionInverse {
    /// Budget-table writes must retain the exact mode identity that was active
    /// when they were committed. Transaction inverses intentionally remain
    /// usable across budget conversion.
    var requiresBudgetModeIdentity: Bool {
        switch self {
        case .assign, .move, .template:
            true
        case .carryover:
            // Carryover is currently metadata-only in History, but it writes
            // the budget table and must retain identity if undo is enabled.
            true
        case .createTransaction, .editTransaction, .deleteTransaction,
                .categorize, .payee, .rule, .account, .learningPref,
                .transactionMetadata, .transactionBatch, .transactionDuplicate,
                .transactionMerge, .reconciliation:
            false
        }
    }

    /// The budget month the gesture wrote into. All v1 kinds are month-scoped.
    var month: String {
        switch self {
        case .assign(let assign):
            return assign.month
        case .move(let move):
            return move.month
        case .template(let template):
            return template.month
        case .createTransaction(let create):
            return create.month
        case .editTransaction(let edit):
            return edit.month
        case .deleteTransaction(let delete):
            return delete.month
        case .categorize(let categorize):
            return categorize.month
        case .payee, .rule, .account, .learningPref, .reconciliation:
            return ""
        case .carryover(let carryover):
            return carryover.startMonth
        case .transactionMetadata(let metadata):
            return metadata.month
        case .transactionBatch:
            return ""
        case .transactionDuplicate, .transactionMerge:
            return ""
        }
    }

    var learning: BudgetActionLearningSideEffect {
        switch self {
        case .createTransaction(let create): create.learning
        case .editTransaction(let edit): edit.learning
        case .categorize(let categorize): categorize.learning
        case .transactionBatch(let batch): batch.learning
        case .transactionDuplicate, .transactionMerge: .empty
        case .assign, .move, .template, .deleteTransaction,
                .payee, .rule, .account, .carryover, .learningPref, .transactionMetadata, .reconciliation:
            .empty
        }
    }

    var transactionIDs: [String] {
        switch self {
        case .createTransaction(let create):
            create.transactionIDs
        case .deleteTransaction(let delete):
            delete.transactionIDs
        case .editTransaction(let edit):
            edit.allAfterSnapshots.map(\.id)
        case .categorize(let categorize):
            categorize.items.map(\.transactionID)
        case .transactionBatch(let batch):
            batch.afterSnapshots.map(\.id)
        case .transactionDuplicate(let duplicate):
            duplicate.afterSnapshots.map(\.id)
        case .transactionMerge(let merge):
            merge.afterSnapshots.map(\.id)
        // A reconciliation step compares its own rows (`ReconciliationLiveState`).
        case .assign, .move, .template,
                .payee, .rule, .account, .carryover, .learningPref, .transactionMetadata, .reconciliation:
            []
        }
    }

    func appending(learning: BudgetActionLearningSideEffect) -> BudgetActionInverse {
        guard !learning.isEmpty else { return self }
        switch self {
        case .createTransaction(var create):
            create.learning = learning
            return .createTransaction(create)
        case .editTransaction(var edit):
            edit.learning = learning
            return .editTransaction(edit)
        case .categorize(var categorize):
            categorize.learning = learning
            return .categorize(categorize)
        case .transactionBatch(var batch):
            batch.learning = learning
            return .transactionBatch(batch)
        case .transactionDuplicate, .transactionMerge:
            return self
        case .assign, .move, .template, .deleteTransaction,
                .payee, .rule, .account, .carryover, .learningPref, .transactionMetadata, .reconciliation:
            return self
        }
    }
}

/// A user gesture as submitted, before live cells are read. The write path
/// turns this into a summary and inverse inside the commit transaction so a
/// concurrent Shortcuts write cannot race the before-values.
enum BudgetActionDescriptor: Equatable, Sendable {
    case assign(month: String, categoryID: String, budgeted: Int)
    case move(month: String, legs: [BudgetMoveLeg])
    /// `assignments` are the engine's resulting amounts; the commit pairs them
    /// with live before-values to build the recorded facts. Empty for an
    /// apply that changes only goals. `cells` is every cell the apply wrote,
    /// for its undo.
    case template(
        month: String,
        mode: BudgetTemplateApplicationMode,
        assignments: [BudgetTemplateAssignment],
        cells: [BudgetTemplateCellWrite]
    )
    case createTransaction(CreateTransactionDescriptor)
    case editTransaction(EditTransactionDescriptor)
    case deleteTransaction(DeleteTransactionDescriptor)
    case categorize(CategorizeTransactionDescriptor)
    case transactionBatch(TransactionBatchActionDescriptor)
    case transactionDuplicate(TransactionDuplicateActionDescriptor)
    case transactionMerge(TransactionMergeActionDescriptor)
    case payee(PayeeActionDescriptor)
    case rule(RuleActionDescriptor)
    case account(AccountActionDescriptor)
    case carryover(CarryoverActionDescriptor)
    case learningPref(LearningPrefActionDescriptor)
    case transactionMetadata(TransactionMetadataActionDescriptor)
    case reconciliation(ReconciliationActionDescriptor)
}

extension BudgetActionInverse: Codable {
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
            self = .move(try payload.decode(MoveBudgetActionInverse.self, forKey: .payload))
        case .template:
            self = .template(try payload.decode(TemplateBudgetAction.self, forKey: .payload))
        case .createTransaction:
            self = .createTransaction(try payload.decode(CreateTransactionInverse.self, forKey: .payload))
        case .editTransaction:
            self = .editTransaction(try payload.decode(EditTransactionInverse.self, forKey: .payload))
        case .deleteTransaction:
            self = .deleteTransaction(try payload.decode(DeleteTransactionInverse.self, forKey: .payload))
        case .categorize:
            self = .categorize(try payload.decode(CategorizeTransactionInverse.self, forKey: .payload))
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
            self = .transactionBatch(try payload.decode(TransactionBatchTransactionInverse.self, forKey: .payload))
        case .transactionDuplicate:
            self = .transactionDuplicate(try payload.decode(TransactionDuplicateTransactionInverse.self, forKey: .payload))
        case .transactionMerge:
            self = .transactionMerge(try payload.decode(TransactionMergeTransactionInverse.self, forKey: .payload))
        case .reconciliation:
            self = .reconciliation(try payload.decode(ReconciliationActionInverse.self, forKey: .payload))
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
