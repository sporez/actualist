import Foundation

/// Why a recorded gesture cannot be undone right now. Typed; user-facing copy
/// lives in the History presentation layer.
enum BudgetActionUndoBlock: Equatable, Sendable {
    /// Record is no longer `applied` (already undone by a previous undo).
    case alreadyUndone
    /// A category named by the inverse no longer exists.
    case categoryMissing
    /// A live cell no longer matches the recorded after-state (later local or
    /// synced change). Undo would clobber it, so it refuses.
    case changedSinceApplied
    /// Restoring the recorded amount would exceed the supported range.
    case amountOutOfRange
    /// A transaction named by the inverse no longer exists.
    case transactionMissing
    /// Undo create, but the transaction is already tombstoned.
    case alreadyTombstoned
    /// Undo delete, but the transaction is already live again.
    case alreadyLive
    /// A later edit owns a field this inverse would restore.
    case transactionChanged
    /// Split / transfer graph no longer matches the recorded shape.
    case graphRewritten
    /// An edit that changed a split or a transfer, for which History recorded too little to reverse it.
    case editNotReversible
    /// A category-learning rule that rode along with this gesture changed later.
    case sideEffectChanged
    /// A transaction in a reviewed batch, or any cell/graph relationship it
    /// captured, changed after the batch was applied.
    case batchChanged
    /// A transaction command's complete graph or any captured row changed later.
    case transactionCommandChanged
    /// The action predates a budget conversion, or its legacy row has no
    /// trustworthy identity. Undo must never write into the active table.
    case budgetModeChanged
    /// The row is only shown in History: it recorded nothing an undo could restore.
    case notOfferedFromHistory
    /// A payee cell the action wrote changed later.
    case payeeChanged
    /// The category-learning preference changed later.
    case learningPreferenceChanged
    /// Restoring would put a transaction into an account or category that was
    /// deleted since. A closed account that still exists is allowed.
    case referencedRowMissing
    /// The undo would change a transaction reconciled after the action.
    case transactionReconciled
    /// The account's reconciliation date or one of the step's rows changed later.
    case reconciliationChanged

    /// Shared copy for undo refusals surfaced through `LocalFirstError`
    /// (store-thrown) and the History review sheet.
    var userFacingReason: String {
        switch self {
        case .alreadyUndone:
            "This action was already undone."
        case .categoryMissing:
            "A category from this action no longer exists."
        case .changedSinceApplied:
            "Something changed a category after this action. Undo would overwrite that newer change, so it was not done."
        case .amountOutOfRange:
            "Undo would restore an amount too large to save."
        case .transactionMissing:
            "A transaction from this action no longer exists."
        case .transactionChanged:
            "Something changed this transaction after this action. Undo would overwrite that newer change, so it was not done."
        case .alreadyTombstoned:
            "This transaction was already deleted."
        case .alreadyLive:
            "This transaction is already restored."
        case .graphRewritten:
            "This transaction was split, transferred, or edited after this action, so undo is not safe."
        case .editNotReversible:
            "This edit changed a split or a transfer in a way History can't undo."
        case .sideEffectChanged:
            "A rule that learned a category from this action changed later, so undo is not safe."
        case .batchChanged:
            "A transaction from this batch changed later. Undo would overwrite newer data, so it was not done."
        case .transactionCommandChanged:
            "A transaction or linked entry changed after this action. Undo would overwrite newer data, so it was not done."
        case .budgetModeChanged:
            "This budget changed after the action. Undo is not available for this older action."
        case .notOfferedFromHistory:
            "This change cannot be undone from History."
        case .payeeChanged:
            "Something changed this payee after this action. Undo would overwrite that newer change, so it was not done."
        case .learningPreferenceChanged:
            "Category learning was changed again after this action. Undo would overwrite that newer change, so it was not done."
        case .referencedRowMissing:
            "An account or category from this action was deleted. Undo would put transactions back into it, so it was not done."
        case .transactionReconciled:
            "A transaction from this action was reconciled later. Undo would change a reconciled balance, so it was not done."
        case .reconciliationChanged:
            "This account's reconciliation changed after this action. Undo would overwrite that newer change, so it was not done."
        }
    }
}

/// A template-applied category's live budget row, read for its undo.
struct BudgetTemplateLiveCells: Equatable, Sendable {
    var amount: Int
    var goal: BudgetGoalCells
}

/// The cells a template undo writes back for one category. Nil leaves a cell
/// as it is.
struct BudgetTemplateCellRestore: Equatable, Sendable {
    var categoryID: String
    var amount: Int?
    var goal: BudgetGoalCells?
}

/// Compensating write produced by a clean invert. The undo commit turns this
/// into CRDT messages through the normal builders.
enum BudgetActionUndoPlan: Equatable, Sendable {
    /// `categoryID` → absolute budgeted amount to write.
    case assignments(targets: [String: Int])
    /// Every cell a template apply wrote, back to its value before (sorted by category).
    case restoreTemplateCells([BudgetTemplateCellRestore])
    case tombstoneTransactions(
        transactionIDs: [String],
        createdPayeeID: String?,
        learning: BudgetActionLearningSideEffect
    )
    /// `transferLinks` maps a deleted transfer leg to the leg it was linked to, which
    /// the delete cleared (Actual's `onDelete`).
    case unTombstoneTransactions(transactionIDs: [String], transferLinks: [String: String] = [:])
    case restoreSnapshots(
        snapshots: [TransactionUndoSnapshot],
        createdPayeeID: String?,
        learning: BudgetActionLearningSideEffect
    )
    /// A plain transaction that `edit` turned into a transfer, back as it was, without the added row.
    case removeAddedTransfer(edit: EditTransactionInverse, addedRowID: String)
    case restoreCategories(
        items: [BudgetCategorizeFact],
        learning: BudgetActionLearningSideEffect
    )
    case restoreBatchTransactions(
        snapshots: [TransactionBatchTransactionSnapshot],
        learning: BudgetActionLearningSideEffect
    )
    /// The two rows of a Make Transfer as they were before it.
    case restoreLinkedTransactions([TransactionBatchTransactionSnapshot])
    case tombstoneDuplicateTransactions(transactionIDs: [String])
    case restoreMergedTransactions(snapshots: [TransactionBatchTransactionSnapshot])
    /// Every cell a payee action changed, back to its value before.
    case restorePayeeCells([PayeeCellChange])
    /// The stored category-learning preference before; nil when there was none.
    case restoreLearningPreference(String?)
    case restoreReconciliation(ReconciliationActionInverse)
}

/// Result of running an inverse against live cells.
enum BudgetActionUndoEvaluation: Equatable, Sendable {
    case clean(BudgetActionUndoPlan)
    case blocked(BudgetActionUndoBlock)
}

/// What the undo review shows before the user confirms: current → proposed per
/// category, or the typed block reason with no proposed writes.
struct BudgetActionUndoPreview: Equatable, Sendable {
    struct Entry: Equatable, Sendable {
        var categoryID: String
        var current: Int
        var proposed: Int
    }

    struct TransactionLine: Equatable, Sendable {
        enum Effect: String, Equatable, Sendable {
            case delete
            case restore
            case recategorize
            case edit
            case cleared
            case duplicateRemoval
            case mergeRestoration
            case unlinkTransfer
            case transferRemoval
        }

        var id: String
        var payeeName: String? = nil
        var amount: Int?
        var currentCategoryID: String? = nil
        var proposedCategoryID: String? = nil
        var effect: Effect
        var currentCleared: Bool? = nil
        var proposedCleared: Bool? = nil
        var proposedAmount: Int? = nil
        var isLinkedEntry: Bool = false
        /// Where the transaction is once undone, for a line that names one stored row.
        var accountID: String? = nil
        var accountName: String? = nil
    }

    /// One thing the undo of a payee or category-learning action changes back.
    struct PayeeLine: Equatable, Sendable {
        enum Effect: Equatable, Sendable {
            case remove
            case restore
            case unmerge
            case rename(current: String?, proposed: String?)
            case favorite(proposed: Bool)
            case learnCategories(proposed: Bool)
            case globalLearning(proposed: Bool)
        }

        /// Empty for the global preference.
        var payeeID: String
        var payeeName: String?
        var effect: Effect
    }

    var actionID: String
    var month: String
    var entries: [Entry]
    var transactionLines: [TransactionLine] = []
    var payeeLines: [PayeeLine] = []
    var block: BudgetActionUndoBlock?

    var isUndoable: Bool {
        block == nil
    }
}

/// Pure conflict check + target computation shared by the undo preview and the
/// atomic undo commit. Under LIFO undo the affected cells are still at their
/// recorded after-state; anything else means a later local or synced change
/// owns them and the undo refuses instead of clobbering.
enum BudgetActionUndo {
    /// `liveBudgeted` covers every category id the inverse touches, and
    /// `liveTemplateCells` every category a template apply's `cells` name; a
    /// `nil` value means the category no longer exists.
    static func evaluate(
        record: BudgetActionRecord,
        liveBudgeted: [String: Int?],
        liveTemplateCells: [String: BudgetTemplateLiveCells?] = [:],
        livePayeeCells: PayeeActionLiveCells = PayeeActionLiveCells(),
        currentModeIdentity: BudgetModeIdentity? = nil,
        liveTransactions: [String: TransactionUndoSnapshot?] = [:],
        liveTransactionBatchSnapshots: [String: TransactionBatchTransactionSnapshot?] = [:],
        liveRuleActions: [String: String?] = [:],
        liveReferences: RestoredReferences? = nil,
        liveReconciliation: ReconciliationLiveState = ReconciliationLiveState(),
        liveTransferConversion: TransferConversionLiveState? = nil
    ) -> BudgetActionUndoEvaluation {
        guard record.status == .applied else {
            return .blocked(.alreadyUndone)
        }

        // Transaction undo is independent of envelope/tracking conversion.
        // Budget-table inverses require an exact identity match, including the
        // conversion revision, so converting back cannot revive an old undo.
        if record.inverse.requiresBudgetModeIdentity,
           record.modeIdentity == nil || record.modeIdentity != currentModeIdentity {
            return .blocked(.budgetModeChanged)
        }

        switch record.inverse {
        case .assign(let assign):
            guard let live = liveBudgeted[assign.categoryID] ?? nil else {
                return .blocked(.categoryMissing)
            }
            guard live == assign.after else {
                return .blocked(.changedSinceApplied)
            }
            guard let target = restoredAmount(assign.before) else {
                return .blocked(.amountOutOfRange)
            }
            return .clean(.assignments(targets: [assign.categoryID: target]))

        case .move(let move):
            var deltas: [String: Int] = [:]
            for leg in move.legs {
                if let fromCategoryID = leg.fromCategoryID {
                    deltas[fromCategoryID, default: 0] -= leg.amount
                }
                if let toCategoryID = leg.toCategoryID {
                    deltas[toCategoryID, default: 0] += leg.amount
                }
            }
            var targets: [String: Int] = [:]
            for (categoryID, previous) in move.previousBudgeted {
                guard let live = liveBudgeted[categoryID] ?? nil else {
                    return .blocked(.categoryMissing)
                }
                let (expected, overflow) = previous.addingReportingOverflow(deltas[categoryID] ?? 0)
                guard !overflow, live == expected else {
                    return .blocked(.changedSinceApplied)
                }
                guard let target = restoredAmount(previous) else {
                    return .blocked(.amountOutOfRange)
                }
                targets[categoryID] = target
            }
            return .clean(.assignments(targets: targets))

        case .template(let template):
            if let cells = template.cells {
                return templateCellRestores(cells, live: liveTemplateCells)
            }
            var targets: [String: Int] = [:]
            for entry in template.entries {
                guard let live = liveBudgeted[entry.categoryID] ?? nil else {
                    return .blocked(.categoryMissing)
                }
                guard live == entry.after else {
                    return .blocked(.changedSinceApplied)
                }
                guard let target = restoredAmount(entry.before) else {
                    return .blocked(.amountOutOfRange)
                }
                targets[entry.categoryID] = target
            }
            return .clean(.assignments(targets: targets))

        case .createTransaction(let create):
            if let block = learningBlock(create.learning, liveRuleActions: liveRuleActions) {
                return .blocked(block)
            }
            if let block = createGraphBlock(create, live: liveTransactions) {
                return .blocked(block)
            }
            return .clean(.tombstoneTransactions(
                transactionIDs: create.transactionIDs,
                createdPayeeID: create.createdPayeeID,
                learning: create.learning
            ))

        case .deleteTransaction(let delete):
            if let block = deleteGraphBlock(delete, live: liveTransactions) {
                return .blocked(block)
            }
            if referencesMissing(record.inverse, liveTransactions: liveTransactions, live: liveReferences) {
                return .blocked(.referencedRowMissing)
            }
            var transferLinks: [String: String] = [:]
            if case .transfer(let pairedID) = delete.graph,
               let deletedID = delete.transactionIDs.first(where: { $0 != pairedID }) {
                transferLinks[deletedID] = pairedID
            } else if case .split(let childIDs) = delete.graph {
                // A deleted transfer child loses its link, but its tombstoned counterpart keeps the backlink.
                let rows: [TransactionUndoSnapshot] = delete.transactionIDs.compactMap { liveTransactions[$0] ?? nil }
                let backlinks = Dictionary(grouping: rows, by: \.transferID)
                for row in rows where childIDs.contains(row.id) && row.transferID == nil {
                    if let matches = backlinks[row.id], matches.count == 1,
                       matches[0].amount.magnitude == row.amount.magnitude {
                        transferLinks[row.id] = matches[0].id
                    }
                }
            }
            return .clean(.unTombstoneTransactions(transactionIDs: delete.transactionIDs, transferLinks: transferLinks))

        case .editTransaction(let edit):
            guard edit.isReversible else {
                return .blocked(.editNotReversible)
            }
            if let block = learningBlock(edit.learning, liveRuleActions: liveRuleActions) {
                return .blocked(block)
            }
            for snapshot in edit.allAfterSnapshots {
                guard let live = liveTransactions[snapshot.id] ?? nil else {
                    return .blocked(.transactionMissing)
                }
                if live.tombstone {
                    return .blocked(.alreadyTombstoned)
                }
                guard live.matches(snapshot) else {
                    return .blocked(.transactionChanged)
                }
            }
            if let added = edit.addedTransferRow {
                guard let live = liveTransferConversion, !live.addedRowIsImported else {
                    return .blocked(.transactionChanged)
                }
                if let schedule = edit.transferConversion?.schedule {
                    guard live.scheduleID == schedule.after else { return .blocked(.transactionChanged) }
                } else if live.scheduleID != nil {
                    // An older version did not record whether the edit linked this schedule.
                    return .blocked(.editNotReversible)
                }
                guard live.hasRestoredReferences else { return .blocked(.referencedRowMissing) }
                return .clean(.removeAddedTransfer(edit: edit, addedRowID: added.id))
            }
            return .clean(.restoreSnapshots(
                snapshots: edit.allBeforeSnapshots,
                createdPayeeID: edit.createdPayeeID,
                learning: edit.learning
            ))

        case .categorize(let categorize):
            if let block = learningBlock(categorize.learning, liveRuleActions: liveRuleActions) {
                return .blocked(block)
            }
            var restorables: [BudgetCategorizeFact] = []
            var blockedCount = 0
            for item in categorize.items {
                guard let live = liveTransactions[item.transactionID] ?? nil else {
                    blockedCount += 1
                    continue
                }
                if live.tombstone {
                    blockedCount += 1
                    continue
                }
                if live.categoryID != item.afterCategoryID {
                    blockedCount += 1
                    continue
                }
                restorables.append(item)
            }
            guard !restorables.isEmpty else {
                return .blocked(blockedCount == categorize.items.count ? .transactionChanged : .transactionMissing)
            }
            return .clean(.restoreCategories(items: restorables, learning: categorize.learning))

        case .transactionBatch(let batch):
            if let block = learningBlock(batch.learning, liveRuleActions: liveRuleActions) {
                return .blocked(block)
            }
            guard !batch.afterSnapshots.isEmpty,
                  batch.beforeSnapshots.map(\.id) == batch.afterSnapshots.map(\.id) else {
                return .blocked(.batchChanged)
            }
            for expected in batch.afterSnapshots {
                guard let live = liveTransactionBatchSnapshots[expected.id] ?? nil,
                      expected.matches(live) else {
                    return .blocked(.batchChanged)
                }
            }
            if referencesMissing(record.inverse, liveTransactions: liveTransactions, live: liveReferences) {
                return .blocked(.referencedRowMissing)
            }
            if batch.operation == .makeTransfer {
                return .clean(.restoreLinkedTransactions(
                    batch.beforeSnapshots.filter { batch.selectedTransactionIDs.contains($0.id) }
                ))
            }
            return .clean(.restoreBatchTransactions(
                snapshots: batch.beforeSnapshots,
                learning: batch.learning
            ))

        case .transactionDuplicate(let duplicate):
            guard record.kind == .transactionDuplicate,
                  case .transactionDuplicate(let summary) = record.summary,
                  TransactionCommandActionValidation.duplicate(summary: summary, inverse: duplicate) else {
                return .blocked(.transactionCommandChanged)
            }
            for expected in duplicate.afterSnapshots {
                guard let live = liveTransactionBatchSnapshots[expected.id] ?? nil,
                      expected.matches(live) else {
                    return .blocked(.transactionCommandChanged)
                }
            }
            return .clean(.tombstoneDuplicateTransactions(
                transactionIDs: duplicate.afterSnapshots.map(\.id)
            ))

        case .transactionMerge(let merge):
            guard record.kind == .transactionMerge,
                  case .transactionMerge(let summary) = record.summary,
                  TransactionCommandActionValidation.merge(summary: summary, inverse: merge) else {
                return .blocked(.transactionCommandChanged)
            }
            for expected in merge.afterSnapshots {
                guard let live = liveTransactionBatchSnapshots[expected.id] ?? nil,
                      expected.matches(live) else {
                    return .blocked(.transactionCommandChanged)
                }
            }
            if referencesMissing(record.inverse, liveTransactions: liveTransactions, live: liveReferences) {
                return .blocked(.referencedRowMissing)
            }
            return .clean(.restoreMergedTransactions(snapshots: merge.beforeSnapshots))

        case .payee(let payee):
            guard let changes = payee.changes else {
                return .blocked(.notOfferedFromHistory)
            }
            // A later change to a cell the action did not write stays and does not block.
            guard changes.allSatisfy({ (livePayeeCells.cells[$0.cell] ?? .absent) == $0.change.after }) else {
                return .blocked(.payeeChanged)
            }
            return .clean(.restorePayeeCells(changes))

        case .learningPref(let learning):
            guard let change = learning.changes else {
                return .blocked(.notOfferedFromHistory)
            }
            guard livePayeeCells.learningPreference == change.after else {
                return .blocked(.learningPreferenceChanged)
            }
            return .clean(.restoreLearningPreference(change.before))

        case .reconciliation(let step):
            let live = liveReconciliation
            guard live.accountIsLive,
                  live.lastReconciled == step.lastReconciled.after,
                  live.otherLineIDs == step.otherLineIDs,
                  step.transactionIDs.allSatisfy({ id in
                      guard let row = live.rows[id] else { return false }
                      return row.isLive && row.accountID == step.accountID && row.isLocked == (step.operation == .lock)
                          && (step.operation == .lock || step.unlockedRows[id] == row.facts)
                  }) else {
                return .blocked(.reconciliationChanged)
            }
            return .clean(.restoreReconciliation(step))

        case .rule, .account, .carryover, .transactionMetadata:
            return .blocked(.notOfferedFromHistory)
        }
    }

    /// Accounts and non-null categories that a delete, batch or merge undo would
    /// restore rows into. Delete reads the current (tombstoned) rows, so both
    /// transfer legs and split children are included. Other inverses restore none.
    struct RestoredReferences: Equatable, Sendable {
        var accountIDs: Set<String> = []
        var categoryIDs: Set<String> = []
    }

    static func restoredReferences(
        inverse: BudgetActionInverse,
        liveTransactions: [String: TransactionUndoSnapshot?]
    ) -> RestoredReferences {
        var references = RestoredReferences()
        func add(accountID: String?, categoryID: String?) {
            if let accountID { references.accountIDs.insert(accountID) }
            if let categoryID { references.categoryIDs.insert(categoryID) }
        }
        switch inverse {
        case .deleteTransaction:
            for snapshot in liveTransactions.values.compactMap({ $0 }) {
                add(accountID: snapshot.accountID, categoryID: snapshot.categoryID)
            }
        case .transactionBatch(let batch):
            for snapshot in batch.beforeSnapshots { add(accountID: snapshot.accountID, categoryID: snapshot.assignedCategoryID) }
            references.categoryIDs.subtract(batch.obsoleteCategoryIDs ?? [])
        case .transactionMerge(let merge):
            for snapshot in merge.beforeSnapshots { add(accountID: snapshot.accountID, categoryID: snapshot.assignedCategoryID) }
        case .assign, .move, .template, .createTransaction, .editTransaction, .categorize,
                .transactionDuplicate, .payee, .rule, .account, .carryover, .learningPref,
                .transactionMetadata, .reconciliation:
            break
        }
        return references
    }

    /// `live` is the subset of `restoredReferences` that still exists; nil means
    /// the caller did not check.
    private static func referencesMissing(
        _ inverse: BudgetActionInverse,
        liveTransactions: [String: TransactionUndoSnapshot?],
        live: RestoredReferences?
    ) -> Bool {
        guard let live else { return false }
        let required = restoredReferences(inverse: inverse, liveTransactions: liveTransactions)
        return !required.accountIDs.isSubset(of: live.accountIDs)
            || !required.categoryIDs.isSubset(of: live.categoryIDs)
    }

    private static func learningBlock(
        _ learning: BudgetActionLearningSideEffect,
        liveRuleActions: [String: String?]
    ) -> BudgetActionUndoBlock? {
        guard !learning.isEmpty else { return nil }
        for ruleID in learning.createdRuleIDs {
            guard liveRuleActions[ruleID] ?? nil != nil else {
                return .sideEffectChanged
            }
        }
        for update in learning.updatedRules {
            guard let live = liveRuleActions[update.ruleID] ?? nil else {
                return .sideEffectChanged
            }
            if live != update.afterActionsJSON {
                return .sideEffectChanged
            }
        }
        return nil
    }

    private static func createGraphBlock(
        _ create: CreateTransactionInverse,
        live: [String: TransactionUndoSnapshot?]
    ) -> BudgetActionUndoBlock? {
        for id in create.transactionIDs {
            guard let snapshot = live[id] ?? nil else {
                return .transactionMissing
            }
            if snapshot.tombstone {
                return .alreadyTombstoned
            }
        }
        return graphMismatch(create.graph, primaryID: create.primaryTransactionID, live: live)
    }

    private static func deleteGraphBlock(
        _ delete: DeleteTransactionInverse,
        live: [String: TransactionUndoSnapshot?]
    ) -> BudgetActionUndoBlock? {
        for id in delete.transactionIDs {
            guard let snapshot = live[id] ?? nil else {
                return .transactionMissing
            }
            if !snapshot.tombstone {
                return .alreadyLive
            }
        }
        return nil
    }

    private static func graphMismatch(
        _ graph: BudgetTransactionGraph,
        primaryID: String,
        live: [String: TransactionUndoSnapshot?]
    ) -> BudgetActionUndoBlock? {
        guard let primary = live[primaryID] ?? nil else {
            return .transactionMissing
        }
        switch graph {
        case .simple:
            if primary.isParent || primary.isChild || primary.transferID != nil {
                return .graphRewritten
            }
        case .transfer(let pairedID):
            if primary.transferID != pairedID {
                return .graphRewritten
            }
            guard let pair = live[pairedID] ?? nil, !pair.tombstone else {
                return .graphRewritten
            }
        case .split(let childIDs):
            if !primary.isParent {
                return .graphRewritten
            }
            let liveChildren = Set(
                live.values.compactMap { snapshot -> String? in
                    guard let snapshot, snapshot.parentID == primaryID, !snapshot.tombstone else {
                        return nil
                    }
                    return snapshot.id
                }
            )
            if liveChildren != Set(childIDs) {
                return .graphRewritten
            }
        }
        return nil
    }

    /// Actual's undo writes every cell the apply wrote back to its old value. A
    /// cell the apply changed must still hold what it wrote, or a later change
    /// owns it and the undo refuses. A cell the apply rewrote with the value it
    /// already had is written again only while it still holds that value, so a
    /// later change to it neither blocks the undo nor is overwritten.
    private static func templateCellRestores(
        _ facts: [BudgetTemplateCellFact],
        live: [String: BudgetTemplateLiveCells?]
    ) -> BudgetActionUndoEvaluation {
        var restores: [BudgetTemplateCellRestore] = []
        for fact in facts.sorted(by: { $0.categoryID < $1.categoryID }) {
            let changesSomething = fact.amount.map { $0.before != $0.after } == true
                || fact.goal.map { $0.before != $0.after } == true
            guard let cells = live[fact.categoryID] ?? nil else {
                if changesSomething { return .blocked(.categoryMissing) }
                continue
            }
            var restore = BudgetTemplateCellRestore(categoryID: fact.categoryID)
            if let change = fact.amount {
                switch restoredCell(change, live: cells.amount) {
                case .blocked:
                    return .blocked(.changedSinceApplied)
                case .write(let amount):
                    guard let amount = restoredAmount(amount) else { return .blocked(.amountOutOfRange) }
                    restore.amount = amount
                case .keep:
                    break
                }
            }
            if let change = fact.goal {
                switch restoredCell(change, live: cells.goal) {
                case .blocked:
                    return .blocked(.changedSinceApplied)
                case .write(let goal):
                    restore.goal = goal
                case .keep:
                    break
                }
            }
            if restore.amount != nil || restore.goal != nil {
                restores.append(restore)
            }
        }
        return .clean(.restoreTemplateCells(restores))
    }

    private enum CellRestore<Value> {
        case write(Value)
        case keep
        case blocked
    }

    private static func restoredCell<Value: Equatable>(_ change: BudgetCellChange<Value>, live: Value) -> CellRestore<Value> {
        if change.before == change.after {
            return live == change.before ? .write(change.before) : .keep
        }
        return live == change.after ? .write(change.before) : .blocked
    }

    private static func restoredAmount(_ amount: Int) -> Int? {
        abs(amount) <= Money.maximumUserAmountMinorUnits ? amount : nil
    }
}
