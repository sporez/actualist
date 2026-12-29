import Foundation

/// Split / transfer / simple topology recorded with a transaction gesture.
/// Topology-changing edits are visible in History but not undoable in v1.
enum BudgetTransactionGraph: Equatable, Sendable {
    case simple
    case transfer(pairedID: String)
    case split(childIDs: [String])
}

enum BudgetTransactionGraphKind: String, Codable, Sendable {
    case simple
    case transfer
    case split
}

extension BudgetTransactionGraph {
    var kind: BudgetTransactionGraphKind {
        switch self {
        case .simple: .simple
        case .transfer: .transfer
        case .split: .split
        }
    }
}

/// Display-ready create / delete facts. Amounts are Actual minor units.
struct TransactionBudgetAction: Codable, Equatable, Sendable {
    var month: String
    var amount: Int
    var payeeName: String?
    var categoryID: String?
    var graph: BudgetTransactionGraphKind
    var transactionCount: Int
}

/// Display-ready edit facts.
struct EditTransactionBudgetAction: Codable, Equatable, Sendable {
    var month: String
    var amountBefore: Int
    var amountAfter: Int
    var payeeName: String?
    var graph: BudgetTransactionGraphKind
    var unsafeGraph: Bool
}

/// Display-ready categorize facts. One gesture, N transactions.
struct CategorizeBudgetAction: Codable, Equatable, Sendable {
    var month: String
    var categoryID: String
    var itemCount: Int
}

/// Live / recorded row used by edit inverses and the undo conflict check.
struct TransactionUndoSnapshot: Codable, Equatable, Sendable {
    var id: String
    var accountID: String
    var dateValue: Int
    var amount: Int
    var payeeID: String?
    var categoryID: String?
    var notes: String?
    var cleared: Bool
    var tombstone: Bool
    var transferID: String?
    var isParent: Bool
    var isChild: Bool
    var parentID: String?
    /// Locked by a reconciliation. Nil in rows recorded before History kept it.
    var reconciled: Bool? = nil

    /// Field-level last-write-wins match for "still at after". Notes and
    /// cleared are included so a later untracked memo/cleared edit blocks
    /// instead of being overwritten. The lock is `isLocked(since:)`'s: undo
    /// never writes it, so unlocking a row must not block.
    func matches(_ other: TransactionUndoSnapshot) -> Bool {
        var other = other
        other.reconciled = reconciled
        return self == other
    }

    /// Whether this live row is locked and was not when the action recorded
    /// it. An action confirmed on a locked row stays undoable.
    func isLocked(since recorded: Bool?) -> Bool {
        reconciled == true && recorded != true
    }
}

/// Category-learning rule writes that rode along with a transaction gesture.
struct BudgetActionLearningSideEffect: Codable, Equatable, Sendable {
    var createdRuleIDs: [String]
    var updatedRules: [BudgetActionLearningRuleUpdate]

    static let empty = BudgetActionLearningSideEffect(createdRuleIDs: [], updatedRules: [])

    var isEmpty: Bool { createdRuleIDs.isEmpty && updatedRules.isEmpty }
}

struct BudgetActionLearningRuleUpdate: Codable, Equatable, Sendable {
    var ruleID: String
    var beforeActionsJSON: String
    var afterActionsJSON: String
}

struct CreateTransactionInverse: Codable, Equatable, Sendable {
    var month: String
    var primaryTransactionID: String
    var transactionIDs: [String]
    var graph: BudgetTransactionGraph
    var createdPayeeID: String?
    var learning: BudgetActionLearningSideEffect
    var scheduleAdvancement: SchedulePostAdvancement? = nil
}

struct DeleteTransactionInverse: Codable, Equatable, Sendable {
    var month: String
    var transactionIDs: [String]
    var graph: BudgetTransactionGraph
}

struct EditTransactionInverse: Codable, Equatable, Sendable {
    var month: String
    var primaryBefore: TransactionUndoSnapshot
    var primaryAfter: TransactionUndoSnapshot
    var relatedBefore: [TransactionUndoSnapshot]
    var relatedAfter: [TransactionUndoSnapshot]
    var unsafeGraph: Bool
    var createdPayeeID: String?
    var learning: BudgetActionLearningSideEffect

    var allAfterSnapshots: [TransactionUndoSnapshot] {
        [primaryAfter] + relatedAfter
    }

    var allBeforeSnapshots: [TransactionUndoSnapshot] {
        [primaryBefore] + relatedBefore
    }
}

struct BudgetCategorizeFact: Codable, Equatable, Sendable {
    var transactionID: String
    var beforeCategoryID: String?
    var afterCategoryID: String
    /// As in `TransactionUndoSnapshot.reconciled`, read when the action commits.
    var reconciled: Bool? = nil
}

struct CategorizeTransactionInverse: Codable, Equatable, Sendable {
    var month: String
    var items: [BudgetCategorizeFact]
    var learning: BudgetActionLearningSideEffect
}

/// Submitted create gesture. IDs are known before the write transaction.
struct CreateTransactionDescriptor: Equatable, Sendable {
    var month: String
    var amount: Int
    var payeeName: String?
    var categoryID: String?
    var primaryTransactionID: String
    var transactionIDs: [String]
    var graph: BudgetTransactionGraph
    var createdPayeeID: String?
    var scheduleAdvancement: SchedulePostAdvancement? = nil
}

struct DeleteTransactionDescriptor: Equatable, Sendable {
    var month: String
    var amount: Int
    var payeeName: String?
    var categoryID: String?
    var transactionIDs: [String]
    var graph: BudgetTransactionGraph
}

struct EditTransactionDescriptor: Equatable, Sendable {
    var month: String
    var payeeName: String?
    var transactionID: String
    var affectedIDs: [String]
    var unsafeGraph: Bool
    var createdPayeeID: String?
}

struct CategorizeTransactionDescriptor: Equatable, Sendable {
    var month: String
    var categoryID: String
    var items: [BudgetCategorizeFact]
}

/// Money-flow vs notes/cleared-only. Notes-only and cleared-only edits are
/// recorded as metadata (Phase 4) and do not consume a money-flow slot.
enum BudgetTransactionLogging {
    static func metadataChanges(
        existing: ActualTransaction,
        draft: TransactionDraft
    ) -> (notes: Bool, cleared: Bool) {
        let existingNotes = existing.notes ?? ""
        let draftNotes = draft.notes ?? ""
        let notesChanged = existingNotes != draftNotes
        let existingCleared = existing.cleared ?? false
        let clearedChanged = existingCleared != draft.cleared
        return (notesChanged, clearedChanged)
    }

    static func shouldRecordUpdate(
        existing: ActualTransaction,
        draft: TransactionDraft,
        resolvedPayeeID: String?,
        timeZone: TimeZone = .autoupdatingCurrent
    ) -> Bool {
        if existing.account != draft.accountID {
            return true
        }
        if existing.date != ActualDateOnly.dayID(from: draft.date, timeZone: timeZone) {
            return true
        }
        if (existing.amount ?? 0) != draft.amountMinorUnits {
            return true
        }
        if existing.payee != resolvedPayeeID {
            return true
        }
        if existing.category != draft.categoryID {
            return true
        }
        if existing.isParent != draft.isSplit {
            return true
        }
        if draft.isSplit {
            if existing.subtransactions.count != draft.splits.count {
                return true
            }
            for (child, split) in zip(existing.subtransactions, draft.splits) {
                if (child.amount ?? 0) != split.amountMinorUnits {
                    return true
                }
                if child.category != split.categoryID {
                    return true
                }
                if case .value(let splitPayeeID) = split.payeeID, child.payee != splitPayeeID {
                    return true
                }
            }
        }
        return false
    }

    static func topologyChanged(
        existing: BudgetDatabase.ExistingTransactionState,
        draft: TransactionDraft,
        primaryID: String,
        affectedIDs: [String]
    ) -> Bool {
        if (existing.transferID != nil) != draft.isTransfer {
            return true
        }
        if existing.isParent != draft.isSplit {
            return true
        }
        let beforeRelated = Set(existing.childIDs + [existing.transferID].compactMap { $0 })
        let afterRelated = Set(affectedIDs).subtracting([primaryID])
        return beforeRelated != afterRelated
    }
}

extension BudgetTransactionGraph: Codable {
    private enum CodingKeys: String, CodingKey {
        case type
        case pairedID
        case childIDs
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        switch try container.decode(BudgetTransactionGraphKind.self, forKey: .type) {
        case .simple:
            self = .simple
        case .transfer:
            self = .transfer(pairedID: try container.decode(String.self, forKey: .pairedID))
        case .split:
            self = .split(childIDs: try container.decode([String].self, forKey: .childIDs))
        }
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .simple:
            try container.encode(BudgetTransactionGraphKind.simple, forKey: .type)
        case .transfer(let pairedID):
            try container.encode(BudgetTransactionGraphKind.transfer, forKey: .type)
            try container.encode(pairedID, forKey: .pairedID)
        case .split(let childIDs):
            try container.encode(BudgetTransactionGraphKind.split, forKey: .type)
            try container.encode(childIDs, forKey: .childIDs)
        }
    }
}
