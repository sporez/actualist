import Foundation

/// One row on the History screen. Built by `HistoryRowPresentation` from a
/// persisted `BudgetActionRecord`; the view only binds it.
struct HistoryRowModel: Identifiable, Equatable, Sendable {
    enum Visual: Equatable, Sendable {
        case assign
        case move
        case template
        case createTransaction
        case editTransaction
        case deleteTransaction
        case categorize
        case transactionBatch
        case transactionDuplicate
        case transactionMerge
        case reconciliation
        case metadata
    }

    enum AmountTone: Equatable, Sendable {
        case positive
        case negative
        case neutral
    }

    let id: String
    let title: String
    let detail: String
    let amountText: String?
    let amountTone: AmountTone
    let visual: Visual
    let isUndone: Bool
    /// LIFO: only the newest applied row that takes part in the undo order
    /// offers Undo. Undone rows stay visible and never re-offer it.
    let canUndo: Bool
}

/// What the nested undo review shows. `blockReason` replaces the entries when
/// the conflict check refused the undo.
struct HistoryUndoReviewPresentation: Identifiable, Equatable, Sendable {
    struct Entry: Identifiable, Equatable, Sendable {
        let categoryID: String
        let name: String
        /// The account of a transaction line.
        var detail: String? = nil
        let currentText: String
        let proposedText: String

        var id: String { categoryID }
    }

    let actionID: String
    /// Lead of the row being undone, e.g. "Budgeted $600.00 in Groceries".
    let gestureSummary: String
    let entries: [Entry]
    let blockReason: String?

    var id: String { actionID }
    var isUndoable: Bool { blockReason == nil }
}

/// Pure projection from records to display rows. Amounts and names honor the
/// randomized-display privacy setting.
enum HistoryRowPresentation {
    static func rows(
        from records: [BudgetActionRecord],
        categoryNames: [String: String],
        undoableActionID: String?,
        currentModeIdentity: BudgetModeIdentity? = nil,
        currency: BudgetCurrency,
        privacyEnabled: Bool,
        now: Date = Date()
    ) -> [HistoryRowModel] {
        records.map { record in
            let isCandidate = record.id == undoableActionID && record.status == .applied
            let modeIsUnavailable = record.inverse.requiresBudgetModeIdentity
                && (record.modeIdentity == nil || record.modeIdentity != currentModeIdentity)
            return row(
                for: record,
                categoryNames: categoryNames,
                canUndo: isCandidate && !modeIsUnavailable,
                undoUnavailableReason: isCandidate && modeIsUnavailable
                    ? BudgetActionUndoBlock.budgetModeChanged.userFacingReason : nil,
                currency: currency,
                privacyEnabled: privacyEnabled,
                now: now
            )
        }
    }

    /// Display name for a History category reference. To Budget legs use nil.
    static func displayName(
        for categoryID: String?,
        categoryNames: [String: String],
        privacyEnabled: Bool
    ) -> String {
        guard let categoryID else {
            return "To Budget"
        }
        guard !privacyEnabled else {
            return PrivacyDisplay.sampleName(for: .category, id: categoryID)
        }
        let name = categoryNames[categoryID]?.trimmingCharacters(in: .whitespacesAndNewlines)
        return name?.isEmpty == false ? name! : "Deleted category"
    }

    static func moneyText(
        _ minorUnits: Int,
        seed: String,
        currency: BudgetCurrency,
        privacyEnabled: Bool
    ) -> String {
        PrivacyDisplay.text(minorUnits, enabled: privacyEnabled, seed: seed, currency: currency)
    }

    /// One-line description of the gesture, reused by the undo review header.
    static func gestureSummary(
        for record: BudgetActionRecord,
        categoryNames: [String: String],
        currency: BudgetCurrency,
        privacyEnabled: Bool
    ) -> String {
        switch record.summary {
        case .assign(let assign):
            let amount = moneyText(
                assign.after,
                seed: "\(record.id)-assign",
                currency: currency,
                privacyEnabled: privacyEnabled
            )
            return "Budgeted \(amount) in \(displayName(for: assign.categoryID, categoryNames: categoryNames, privacyEnabled: privacyEnabled))"
        case .move(let move):
            let amount = moneyText(
                move.legs.reduce(0) { $0 + $1.amount },
                seed: "\(record.id)-move",
                currency: currency,
                privacyEnabled: privacyEnabled
            )
            return "Moved \(amount)"
        case .template(let template):
            let action = template.mode == .overwrite ? "overwrite" : "fill"
            guard !template.entries.isEmpty else {
                return "Applied Templates (\(action)), goals only"
            }
            let categories = CountedNoun.text(template.entries.count, "category", plural: "categories")
            return "Applied Templates (\(action)) across \(categories)"
        case .createTransaction(let create):
            return transactionGesture(
                verb: create.graph == .transfer ? "Transferred" : (create.graph == .split ? "Split" : "Added"),
                amount: create.amount,
                payeeName: create.payeeName,
                recordID: record.id,
                currency: currency,
                privacyEnabled: privacyEnabled
            )
        case .editTransaction(let edit):
            return transactionGesture(
                verb: "Edited",
                amount: edit.amountAfter,
                payeeName: edit.payeeName,
                recordID: record.id,
                currency: currency,
                privacyEnabled: privacyEnabled
            )
        case .deleteTransaction(let delete):
            return transactionGesture(
                verb: "Deleted",
                amount: delete.amount,
                payeeName: delete.payeeName,
                recordID: record.id,
                currency: currency,
                privacyEnabled: privacyEnabled
            )
        case .categorize(let categorize):
            return "Categorized \(CountedNoun.text(categorize.itemCount, "transaction"))"
        case .transactionBatch(let batch):
            return batchGestureSummary(batch, categoryNames: categoryNames, privacyEnabled: privacyEnabled)
        case .transactionDuplicate(let duplicate):
            let entries = CountedNoun.text(
                duplicate.duplicateTransactionIDs.count, "duplicate entry", plural: "duplicate entries"
            )
            return "Undo removes \(entries)"
        case .transactionMerge(let merge):
            let linkedCount = max(0, merge.affectedGraphTransactionIDs.count - merge.orderedInputTransactionIDs.count)
            return linkedCount == 0
                ? "Undo restores the merged transactions"
                : "Undo restores the merged transactions and \(linkedCount) linked transactions"
        case .reconciliation(let step):
            return "\(reconciliationTitle(step)) · \(accountName(step, privacyEnabled: privacyEnabled))"
        case .payee, .rule, .account, .carryover, .learningPref, .transactionMetadata:
            return metadataTitle(
                for: record.summary,
                privacyEnabled: privacyEnabled,
                recordID: record.id
            ).title
        }
    }

    private static func metadataTitle(
        for summary: BudgetActionSummary,
        privacyEnabled: Bool,
        recordID: String
    ) -> (title: String, detail: String) {
        switch summary {
        case .payee(let payee):
            let name = payee.names.first.flatMap {
                displayPayee($0, fallbackID: recordID, privacyEnabled: privacyEnabled)
            }
            switch payee.operation {
            case .create: return (name.map { "Added payee · \($0)" } ?? "Added a payee", "Payee")
            case .rename: return (name.map { "Renamed payee · \($0)" } ?? "Renamed a payee", "Payee")
            case .delete: return ("Deleted payee", "Payee")
            case .merge: return ("Merged payees", "Payee")
            case .update: return ("Updated payees", "Payee")
            }
        case .rule(let rule):
            switch rule.operation {
            case .create: return ("Added a rule", "Rule")
            case .update: return ("Updated a rule", "Rule")
            case .delete: return ("Deleted a rule", "Rule")
            }
        case .account(let account):
            let name = privacyEnabled
                ? PrivacyDisplay.sampleName(for: .account, id: account.name)
                : account.name
            let verb: String
            switch account.operation {
            case .rename: verb = "Renamed"
            case .reopen: verb = "Reopened"
            case .close: verb = "Closed"
            case .delete: verb = "Deleted"
            case nil: verb = "Added"
            }
            return ("\(verb) \(name)", account.offbudget ? "Off-budget account" : "Account")
        case .carryover(let carryover):
            let noun = CountedNoun.noun(for: carryover.categoryCount, "category", plural: "categories")
            let countText = carryover.categoryCount == 0 ? "all expense categories" : noun
            return (
                carryover.after ? "Turned on rollover" : "Turned off rollover",
                countText
            )
        case .learningPref(let learning):
            return (learning.after ? "Turned on category learning" : "Turned off category learning", "Payees")
        case .transactionMetadata(let metadata):
            let payee = displayPayee(metadata.payeeName, fallbackID: recordID, privacyEnabled: privacyEnabled)
            if metadata.notesChanged && metadata.clearedChanged {
                return (payee.map { "Updated note and marked cleared · \($0)" } ?? "Updated note and marked cleared", "Transaction")
            }
            if metadata.notesChanged {
                return (payee.map { "Updated note · \($0)" } ?? "Updated note", "Transaction")
            }
            return (payee.map { "Updated cleared · \($0)" } ?? "Updated cleared", "Transaction")
        case .assign, .move, .template, .createTransaction, .editTransaction,
                .deleteTransaction, .categorize, .transactionBatch,
                .transactionDuplicate, .transactionMerge, .reconciliation:
            return ("Updated budget", "")
        }
    }

    private static func reconciliationTitle(_ step: ReconciliationBudgetAction) -> String {
        switch step.operation {
        case .lock: "Locked \(CountedNoun.text(step.transactionCount, "transaction"))"
        case .unlock: "Unlocked \(CountedNoun.text(step.transactionCount, "transaction"))"
        case .date: "Updated reconciliation date"
        }
    }

    private static func accountName(_ step: ReconciliationBudgetAction, privacyEnabled: Bool) -> String {
        privacyEnabled ? PrivacyDisplay.sampleName(for: .account, id: step.accountID) : step.accountName
    }

    /// The review of a reconciliation step, from what the step recorded.
    private static func reconciliationEntry(
        for record: BudgetActionRecord,
        privacyEnabled: Bool,
        now: Date
    ) -> HistoryUndoReviewPresentation.Entry? {
        guard case .reconciliation(let step) = record.summary,
              case .reconciliation(let inverse) = record.inverse else { return nil }
        let current: String
        let proposed: String
        switch step.operation {
        case .lock:
            (current, proposed) = ("Locked", "Unlocked")
        case .unlock:
            (current, proposed) = ("Unlocked", "Locked")
        case .date:
            (current, proposed) = reconciliationDateTexts(
                inverse.lastReconciled, privacyEnabled: privacyEnabled, now: now
            )
        }
        return HistoryUndoReviewPresentation.Entry(
            categoryID: step.accountID,
            name: step.operation == .date ? "Last reconciled" : accountName(step, privacyEnabled: privacyEnabled),
            currentText: current,
            proposedText: proposed
        )
    }

    /// Short dates, or times to the second when those read the same. The row has no room for both.
    private static func reconciliationDateTexts(
        _ change: BudgetCellChange<String?>,
        privacyEnabled: Bool,
        now: Date
    ) -> (String, String) {
        guard !privacyEnabled else { return ("Hidden", "Hidden") }
        func date(_ stored: String?) -> Date? {
            stored.flatMap(Double.init).map { Date(timeIntervalSince1970: $0 / 1_000) }
        }
        let (current, proposed) = (date(change.after), date(change.before))
        func text(_ date: Date?, format: (Date) -> String) -> String {
            date.map(format) ?? "Never"
        }
        let short = { timeText(for: $0, now: now) }
        let seconds = { (date: Date) in date.formatted(date: .omitted, time: .standard) }
        let texts = (text(current, format: short), text(proposed, format: short))
        return texts.0 == texts.1 ? (text(current, format: seconds), text(proposed, format: seconds)) : texts
    }

    private static func transactionGesture(
        verb: String,
        amount: Int,
        payeeName: String?,
        recordID: String,
        currency: BudgetCurrency,
        privacyEnabled: Bool
    ) -> String {
        let amountText = moneyText(amount, seed: "\(recordID)-txn", currency: currency, privacyEnabled: privacyEnabled)
        let payee = displayPayee(payeeName, fallbackID: recordID, privacyEnabled: privacyEnabled)
        if let payee {
            return "\(verb) \(amountText) · \(payee)"
        }
        return "\(verb) \(amountText)"
    }

    /// The undo review: category amounts, or per-transaction and per-payee lines
    /// for gestures that touched those. Privacy seeds are stable per action and line.
    static func undoReview(
        from preview: BudgetActionUndoPreview,
        records: [BudgetActionRecord],
        fallbackSummary: String,
        categoryNames: [String: String],
        currency: BudgetCurrency,
        privacyEnabled: Bool,
        now: Date = Date()
    ) -> HistoryUndoReviewPresentation {
        func money(_ amount: Int, seed: String) -> String {
            moneyText(amount, seed: seed, currency: currency, privacyEnabled: privacyEnabled)
        }
        func category(_ id: String?) -> String {
            displayName(for: id, categoryNames: categoryNames, privacyEnabled: privacyEnabled)
        }

        var entries = preview.entries.map { entry in
            HistoryUndoReviewPresentation.Entry(
                categoryID: entry.categoryID,
                name: category(entry.categoryID),
                currentText: money(entry.current, seed: "\(preview.actionID)-current-\(entry.categoryID)"),
                proposedText: money(entry.proposed, seed: "\(preview.actionID)-proposed-\(entry.categoryID)")
            )
        }
        if entries.isEmpty {
            entries = preview.transactionLines.map { line in
                // The row an edit added is named by what it is, also with Sample Values on.
                let isAddedRow = line.effect == .delete && line.isLinkedEntry
                let name = (isAddedRow ? nil : displayPayee(
                    line.payeeName, fallbackID: line.id, privacyEnabled: privacyEnabled
                )) ?? defaultTransactionLineName(for: line)
                let amountSeed = "\(preview.actionID)-txn-\(line.id)"
                let current: String
                let proposed: String
                switch line.effect {
                case .delete:
                    current = line.amount.map { money($0, seed: amountSeed) } ?? "Transaction"
                    proposed = "Deleted"
                case .restore:
                    current = "Deleted"
                    proposed = line.amount.map { money($0, seed: amountSeed) } ?? "Restored"
                case .recategorize:
                    current = category(line.currentCategoryID)
                    proposed = category(line.proposedCategoryID)
                case .edit:
                    current = line.amount.map { money($0, seed: amountSeed) } ?? "Current"
                    proposed = "Previous"
                case .cleared:
                    current = line.currentCleared == true ? "Cleared" : "Uncleared"
                    proposed = line.proposedCleared == true ? "Cleared" : "Uncleared"
                case .duplicateRemoval:
                    current = line.amount.map { money($0, seed: amountSeed) } ?? "Duplicate"
                    proposed = "Remove duplicate"
                case .mergeRestoration:
                    current = line.amount.map {
                        money($0, seed: "\(preview.actionID)-txn-after-\(line.id)")
                    } ?? "After merge"
                    proposed = line.proposedAmount.map {
                        money($0, seed: "\(preview.actionID)-txn-before-\(line.id)")
                    } ?? "Before merge"
                case .transferRemoval:
                    current = "Transfer"
                    proposed = "Not a transfer"
                case .unlinkTransfer:
                    current = line.amount.map { money($0, seed: amountSeed) } ?? "Transfer"
                    proposed = "Unlinked"
                }
                return HistoryUndoReviewPresentation.Entry(
                    categoryID: line.id,
                    name: name,
                    detail: line.accountName.map {
                        PrivacyDisplay.name($0, enabled: privacyEnabled, kind: .account, id: line.accountID ?? line.id)
                    },
                    currentText: current,
                    proposedText: proposed
                )
            }
        }
        if entries.isEmpty {
            entries = preview.payeeLines.map { payeeEntry(for: $0, privacyEnabled: privacyEnabled) }
        }
        let record = records.first { $0.id == preview.actionID }
        if let record, preview.isUndoable,
           let entry = reconciliationEntry(for: record, privacyEnabled: privacyEnabled, now: now) {
            entries = [entry]
        }
        let summary = record.map {
            gestureSummary(
                for: $0,
                categoryNames: categoryNames,
                currency: currency,
                privacyEnabled: privacyEnabled
            )
        } ?? fallbackSummary
        return HistoryUndoReviewPresentation(
            actionID: preview.actionID,
            gestureSummary: summary,
            entries: entries,
            blockReason: preview.block?.userFacingReason
        )
    }

    private static func payeeEntry(
        for line: BudgetActionUndoPreview.PayeeLine,
        privacyEnabled: Bool
    ) -> HistoryUndoReviewPresentation.Entry {
        func payee(_ name: String?) -> String {
            displayPayee(name, fallbackID: line.payeeID, privacyEnabled: privacyEnabled) ?? "Payee"
        }
        let name: String
        let current: String
        let proposed: String
        switch line.effect {
        case .remove:
            (name, current, proposed) = (payee(line.payeeName), "Added", "Deleted")
        case .restore:
            (name, current, proposed) = (payee(line.payeeName), "Deleted", "Restored")
        case .unmerge:
            (name, current, proposed) = (payee(line.payeeName), "Merged", "Restored")
        case .rename(let currentName, let proposedName):
            (name, current, proposed) = ("Payee", payee(currentName), payee(proposedName))
        case .favorite(let favorite):
            name = payee(line.payeeName)
            (current, proposed) = favorite ? ("Not favorite", "Favorite") : ("Favorite", "Not favorite")
        case .learnCategories(let learns):
            name = payee(line.payeeName)
            (current, proposed) = learns ? ("Learning off", "Learning on") : ("Learning on", "Learning off")
        case .globalLearning(let enabled):
            name = "Category learning"
            (current, proposed) = enabled ? ("Off", "On") : ("On", "Off")
        }
        return HistoryUndoReviewPresentation.Entry(
            categoryID: "\(line.payeeID)-\(name)-\(current)",
            name: name,
            currentText: current,
            proposedText: proposed
        )
    }

    private static func defaultTransactionLineName(
        for line: BudgetActionUndoPreview.TransactionLine
    ) -> String {
        switch line.effect {
        case .duplicateRemoval:
            line.isLinkedEntry ? "Linked duplicate" : "Duplicate"
        case .mergeRestoration:
            line.isLinkedEntry ? "Linked transaction" : "Selected transaction"
        case .delete:
            line.isLinkedEntry ? "Matching transaction" : "Transaction"
        case .restore, .recategorize, .edit, .cleared, .unlinkTransfer, .transferRemoval:
            "Transaction"
        }
    }

    /// History records carry a payee's name but not its ID, so the recorded
    /// name is the identity of the sample name. A record with no name falls
    /// back to `fallbackID`.
    static func displayPayee(
        _ name: String?,
        fallbackID: String,
        privacyEnabled: Bool
    ) -> String? {
        let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines)
        let recordedName = trimmed?.isEmpty == false ? trimmed : nil
        if privacyEnabled {
            return PrivacyDisplay.sampleName(for: .payee, id: recordedName ?? fallbackID)
        }
        return recordedName
    }

    private static func batchGestureSummary(
        _ batch: TransactionBatchBudgetAction,
        categoryNames: [String: String],
        privacyEnabled: Bool
    ) -> String {
        switch batch.operation {
        case .clear:
            let verb = batch.clearTarget == true ? "Cleared" : "Uncleared"
            return "\(verb) \(batch.selectedCount) transactions"
        case .categorize:
            let category = displayName(
                for: batch.categoryID,
                categoryNames: categoryNames,
                privacyEnabled: privacyEnabled
            )
            return "Categorized \(batch.selectedCount) as \(category)"
        case .delete:
            return "Deleted \(batch.selectedCount) transactions"
        case .makeTransfer:
            return "Made a transfer"
        }
    }

    private static func row(
        for record: BudgetActionRecord,
        categoryNames: [String: String],
        canUndo: Bool,
        undoUnavailableReason: String?,
        currency: BudgetCurrency,
        privacyEnabled: Bool,
        now: Date
    ) -> HistoryRowModel {
        let monthTitle = record.month.map { BudgetMonthNavigationPresentation.title(for: $0) } ?? ""
        let timeText = timeText(for: record.createdAt, now: now)
        let occurrence = [monthTitle, timeText].filter { !$0.isEmpty }.joined(separator: " · ")
        let isUndone = record.status == .undone

        let title: String
        let actionDetail: String
        var amountText: String?
        var amountTone: HistoryRowModel.AmountTone = .neutral
        let visual: HistoryRowModel.Visual

        switch record.summary {
        case .assign(let assign):
            let name = displayName(for: assign.categoryID, categoryNames: categoryNames, privacyEnabled: privacyEnabled)
            let afterText = moneyText(assign.after, seed: "\(record.id)-assign-after", currency: currency, privacyEnabled: privacyEnabled)
            let beforeText = moneyText(assign.before, seed: "\(record.id)-assign-before", currency: currency, privacyEnabled: privacyEnabled)
            title = "Budgeted \(afterText) in \(name)"
            actionDetail = "was \(beforeText)"
            let delta = assign.after - assign.before
            let deltaText = moneyText(abs(delta), seed: "\(record.id)-assign-delta", currency: currency, privacyEnabled: privacyEnabled)
            if delta > 0 {
                amountText = "+\(deltaText)"
                amountTone = .positive
            } else if delta < 0 {
                amountText = "-\(deltaText)"
                amountTone = .negative
            } else {
                amountText = nil
            }
            visual = .assign

        case .move(let move):
            if move.legs.count == 1, let leg = move.legs.first {
                let amount = moneyText(leg.amount, seed: "\(record.id)-move", currency: currency, privacyEnabled: privacyEnabled)
                let from = displayName(for: leg.fromCategoryID, categoryNames: categoryNames, privacyEnabled: privacyEnabled)
                let to = displayName(for: leg.toCategoryID, categoryNames: categoryNames, privacyEnabled: privacyEnabled)
                title = "Moved \(amount)"
                actionDetail = "\(from) → \(to)"
            } else {
                let total = move.legs.reduce(0) { $0 + $1.amount }
                title = "Moved \(moneyText(total, seed: "\(record.id)-move", currency: currency, privacyEnabled: privacyEnabled))"
                actionDetail = "\(move.legs.count) transfers"
            }
            visual = .move

        case .template(let template):
            title = template.mode == .overwrite ? "Applied Templates Overwrite" : "Applied Templates"
            // An apply that changed only goals moved no money.
            actionDetail = template.entries.isEmpty
                ? "Goals only"
                : CountedNoun.text(template.entries.count, "category", plural: "categories")
            visual = .template

        case .createTransaction(let create):
            let amount = moneyText(create.amount, seed: "\(record.id)-txn", currency: currency, privacyEnabled: privacyEnabled)
            let payee = displayPayee(create.payeeName, fallbackID: record.id, privacyEnabled: privacyEnabled)
            switch create.graph {
            case .transfer:
                title = "Transferred \(amount)"
            case .split:
                title = "Split \(amount)"
            case .simple:
                title = payee.map { "Added \(amount) · \($0)" } ?? "Added \(amount)"
            }
            actionDetail = create.graph == .simple ? (payee == nil ? "Transaction" : "") : (payee ?? "Transfer")
            amountText = moneyText(abs(create.amount), seed: "\(record.id)-txn-abs", currency: currency, privacyEnabled: privacyEnabled)
            amountTone = create.amount < 0 ? .negative : .positive
            visual = .createTransaction

        case .editTransaction(let edit):
            let amount = moneyText(edit.amountAfter, seed: "\(record.id)-txn", currency: currency, privacyEnabled: privacyEnabled)
            let payee = displayPayee(edit.payeeName, fallbackID: record.id, privacyEnabled: privacyEnabled)
            title = payee.map { "Edited \(amount) · \($0)" } ?? "Edited \(amount)"
            if case .editTransaction(let inverse) = record.inverse, !inverse.isReversible {
                actionDetail = "Cannot undo"
            } else if edit.amountAfter != edit.amountBefore {
                let before = moneyText(edit.amountBefore, seed: "\(record.id)-txn-before", currency: currency, privacyEnabled: privacyEnabled)
                actionDetail = "was \(before)"
            } else {
                actionDetail = "Transaction"
            }
            visual = .editTransaction

        case .deleteTransaction(let delete):
            let amount = moneyText(delete.amount, seed: "\(record.id)-txn", currency: currency, privacyEnabled: privacyEnabled)
            let payee = displayPayee(delete.payeeName, fallbackID: record.id, privacyEnabled: privacyEnabled)
            title = payee.map { "Deleted \(amount) · \($0)" } ?? "Deleted \(amount)"
            actionDetail = "Transaction"
            visual = .deleteTransaction

        case .categorize(let categorize):
            let name = displayName(for: categorize.categoryID, categoryNames: categoryNames, privacyEnabled: privacyEnabled)
            title = "Categorized as \(name)"
            actionDetail = CountedNoun.text(categorize.itemCount, "transaction")
            visual = .categorize

        case .transactionBatch(let batch):
            title = batchGestureSummary(batch, categoryNames: categoryNames, privacyEnabled: privacyEnabled)
            switch batch.operation {
            case .clear:
                actionDetail = batch.clearTarget == true
                    ? "Cleared \(batch.changedCount) entries"
                    : "Uncleared \(batch.changedCount) entries"
            case .categorize:
                actionDetail = "\(batch.changedCount) transaction entries"
            case .delete:
                actionDetail = "Deleted \(batch.changedCount) entries"
            case .makeTransfer:
                actionDetail = "Linked \(batch.changedCount) transactions"
            }
            visual = .transactionBatch

        case .transactionDuplicate(let duplicate):
            let count = duplicate.duplicateTransactionIDs.count
            title = "Duplicated \(CountedNoun.text(count, "transaction entry", plural: "transaction entries"))"
            actionDetail = "Undo removes the duplicates"
            visual = .transactionDuplicate

        case .transactionMerge(let merge):
            let rowCount = merge.affectedGraphTransactionIDs.count
            let linkedCount = max(0, rowCount - merge.orderedInputTransactionIDs.count)
            title = "Merged transactions"
            actionDetail = linkedCount == 0
                ? "Undo restores \(rowCount) rows"
                : "Undo restores \(rowCount) rows, including \(linkedCount) linked entries"
            visual = .transactionMerge

        case .reconciliation(let step):
            title = reconciliationTitle(step)
            actionDetail = accountName(step, privacyEnabled: privacyEnabled)
            visual = .reconciliation

        case .payee, .rule, .account, .carryover, .learningPref, .transactionMetadata:
            let metadata = metadataTitle(
                for: record.summary,
                privacyEnabled: privacyEnabled,
                recordID: record.id
            )
            title = metadata.title
            actionDetail = metadata.detail
            visual = .metadata
        }

        let detail = ([
            isUndone ? "Undone" : nil,
            record.source == .watch ? "Apple Watch" : nil,
            record.source == .automatic ? "Posted automatically" : nil,
            actionDetail, occurrence, undoUnavailableReason
        ].compactMap { $0 })
            .filter { !$0.isEmpty }
            .joined(separator: " · ")

        return HistoryRowModel(
            id: record.id,
            title: title,
            detail: detail,
            amountText: isUndone ? nil : amountText,
            amountTone: isUndone ? .neutral : amountTone,
            visual: visual,
            isUndone: isUndone,
            canUndo: canUndo
        )
    }

    private static func timeText(for date: Date, now: Date) -> String {
        if Calendar.current.isDate(date, inSameDayAs: now) {
            return date.formatted(.dateTime.hour().minute())
        }
        return date.formatted(date: .abbreviated, time: .omitted)
    }
}
