import Foundation

/// What an import's reconcile step decided: the plan and the rows it matched
/// against. The caller turns the plan into messages with `importReconcileWrites`.
struct ImportReconcileOutcome: Sendable {
    let plan: BankSyncReconciliation.Plan
    let existing: [BankSyncReconciliation.Existing]

    var matchedUpdates: [BankSyncReconciliation.MatchedUpdate] {
        plan.entries.compactMap { entry in
            if case .update(let update) = entry { return update }
            return nil
        }
    }

    /// The rows the matched updates write, which the commit re-checks are
    /// still as read (`MatchedRowsUnchanged`).
    var reviewedRows: [BankSyncReconciliation.Existing] {
        let ids = Set(matchedUpdates.flatMap { [$0.existingID] + $0.childIDs + $0.dateChildIDs })
        return existing.filter { ids.contains($0.id) }
    }
}

/// The messages and counters for a plan's matched updates and inserts.
struct ImportReconcileWrites {
    var messages: [ActualSyncDecodedMessage] = []
    /// Local transaction IDs created per account, in insertion order. A
    /// transfer insert also lists its paired leg under the other account.
    var insertedIDsByAccount: [String: [String]] = [:]
    /// The importing account plus every transfer counterpart.
    var affectedAccountIDs: Set<String>
    var insertedCount = 0
    var updatedCount = 0
}

/// The account-agnostic import reconcile step shared by Bank Sync, CSV and
/// Wallet import (upstream `reconcileTransactions`, sync.ts):
/// rule projection (`ImportReconcileProjection`) → `reconcileProjectedImport`
/// → `importReconcileWrites`. The caller owns what is specific to its source:
/// Bank Sync's link identity, generation, opening balance and completion
/// messages; CSV's file mapping and review.
@MainActor
enum ImportReconcileSteps {
    /// Resolve non-transfer payees by name before rules run. The first
    /// match in the loaded payee order wins.
    static func payeeIDsByName(_ payees: [ActualPayee]) -> [String: String] {
        payees.reduce(into: [String: String]()) { result, payee in
            guard payee.transferAccount == nil, let id = payee.id else { return }
            let key = payee.name.lowercased()
            if result[key] == nil {
                result[key] = id
            }
        }
    }

    /// Reads the matching window and plans the projected candidates.
    ///
    /// - Parameters:
    ///   - projected: Rule-adjusted days bound the same search the matcher performs.
    ///   - importedIDs: Ids matched exactly wherever the stored row sits,
    ///     because the exact tier is not date-bound (`imported_id = ?`).
    static func reconcileProjectedImport(
        database: BudgetDatabase,
        accountID: String,
        accountIsOffBudget: Bool,
        importedIDs: Set<String> = [],
        projected: [BankSyncReconciliation.Candidate],
        options: ImportReconcileOptions
    ) async throws -> ImportReconcileOutcome {
        let existing: [BankSyncReconciliation.Existing]
        let suppressed: Set<String>
        if options.mergeExisting {
            existing = try await BankSyncMatchSQL.bankSyncExistingRows(
                accountID: accountID,
                window: BankSyncPlanWorkflows.monthWidenedWindow(candidateDayIDs: projected.map(\.dayID)),
                orImportedIDs: importedIDs,
                in: database
            )
            switch options.reimportDeleted {
            case true?: suppressed = []
            case false?: suppressed = try await BankSyncLinkSQL.bankSyncSuppressedFinancialIDs(
                accountID: accountID, ignoringPreference: true, in: database
            )
            case nil: suppressed = try await BankSyncLinkSQL.bankSyncSuppressedFinancialIDs(accountID: accountID, in: database)
            }
        } else {
            // Actual's addTransactions runs rules but skips matching and deleted-ID checks.
            existing = []
            suppressed = []
        }
        var options = options
        if options.updateDates == nil {
            options.updateDates = try await BankSyncLinkSQL.bankSyncUpdatesDates(accountID: accountID, in: database)
        }
        let plan = await BankSyncReconciliation.planOffMain(
            candidates: projected,
            existing: existing,
            suppressedFinancialIDs: suppressed,
            accountIsOffBudget: accountIsOffBudget,
            options: options
        )
        return ImportReconcileOutcome(plan: plan, existing: existing)
    }

    /// Matched updates first, then inserts, each insert preceded by the
    /// messages that create its payee. Bank Sync prepends its opening balance
    /// and appends its completion messages around this.
    ///
    /// - Parameter sortOrder: The `sort_order` of the insert at an index.
    static func importReconcileWrites(
        database: BudgetDatabase,
        accountID: String,
        accountIsOffBudget: Bool,
        updates: [(update: BankSyncReconciliation.MatchedUpdate, existing: BankSyncReconciliation.Existing)],
        inserts: [BankSyncReconciliation.Candidate],
        options: ImportReconcileOptions,
        sortOrder: (Int) -> Double,
        builder: inout LocalFirstSyncMessageBuilder
    ) async throws -> ImportReconcileWrites {
        var writes = ImportReconcileWrites(affectedAccountIDs: [accountID])
        var resolvedPayeeIDs: [String: String] = [:]
        var knownPayees: [ActualPayee]?
        for (planned, existing) in updates {
            try Task.checkCancellation()
            var update = planned
            if let name = planned.newPayeeName {
                let payee = try await resolveReconcilePayee(
                    named: name,
                    resolvedPayeeIDs: &resolvedPayeeIDs,
                    knownPayees: &knownPayees,
                    database: database,
                    builder: &builder
                )
                update.payeeID = payee.payeeID
                writes.messages.append(contentsOf: payee.messages)
            }
            writes.messages.append(contentsOf: try await BankSyncMatchSQL.makeBankSyncMatchUpdateMessages(
                update: update,
                existing: existing,
                accountIsOffBudget: accountIsOffBudget,
                builder: &builder,
                in: database
            ))
            let transfer = try await BankSyncMatchSQL.makeBankSyncTransferConversionMessages(
                update: update,
                existing: existing,
                builder: &builder,
                in: database
            )
            writes.messages.append(contentsOf: transfer.messages)
            if let destination = transfer.destinationAccountID, let pairedID = transfer.pairedTransactionID {
                writes.affectedAccountIDs.insert(destination)
                writes.insertedIDsByAccount[destination, default: []].append(pairedID)
            }
            writes.updatedCount += 1
        }

        for (index, candidate) in inserts.enumerated() {
            try Task.checkCancellation()
            let transactionID = UUID().uuidString
            let payeeResolution = try await resolveReconcileInsertPayee(
                candidate: candidate,
                resolvedPayeeIDs: &resolvedPayeeIDs,
                knownPayees: &knownPayees,
                database: database,
                builder: &builder
            )
            let transferDestinationID = candidate.isSplit
                ? nil
                : try await TransferSQL.transferAccountID(ifPayee: payeeResolution.payeeID, in: database)
            let draft = try importInsertDraft(
                candidate: candidate,
                accountID: accountID,
                payeeID: payeeResolution.payeeID,
                sortOrder: sortOrder(index),
                accountIsOffBudget: accountIsOffBudget,
                options: options
            )
            let transactionMessages: [ActualSyncDecodedMessage]
            if draft.isSplit {
                let split = try await SplitFamilySQL.createSplitFamilyWrite(
                    draft: draft,
                    parentTransactionID: transactionID,
                    payeeID: payeeResolution.payeeID,
                    builder: &builder,
                    in: database
                )
                transactionMessages = split.messages
                writes.affectedAccountIDs.formUnion(split.affectedAccountIDs)
                // Only counterparts are outside the edited family. Each has one account cell.
                for message in split.messages where !split.editedTransactionIDs.contains(message.row)
                    && TransactionRowColumns.accountAliases.contains(message.column) {
                    if case .string(let destination) = try ActualSyncSQLiteValue(serialized: message.serializedValue) {
                        writes.insertedIDsByAccount[destination, default: []].append(message.row)
                    }
                }
            } else if let transferDestinationID, let payeeID = payeeResolution.payeeID {
                let transfer = try await TransactionCreationSQL.createTransferTransactionMessages(
                    draft: draft,
                    sourceTransactionID: transactionID,
                    payeeID: payeeID,
                    applyDestinationRules: true,
                    builder: &builder,
                    in: database
                )
                transactionMessages = transfer.messages + (try await TransactionCreationSQL.makeImportedIdentityMessages(
                    transactionID: transactionID,
                    importedID: candidate.financialID,
                    importedPayee: candidate.importedPayee,
                    builder: &builder,
                    in: database
                ))
                writes.affectedAccountIDs.insert(transferDestinationID)
                writes.insertedIDsByAccount[transferDestinationID, default: []].append(transfer.pairedTransactionID)
            } else {
                transactionMessages = try await TransactionCreationSQL.createSimpleTransactionMessages(
                    draft,
                    transactionID: transactionID,
                    payeeID: payeeResolution.payeeID,
                    // Upstream inserts a zero-amount row from either source: a
                    // $0.00 bank line, or a split parent in Actual's own CSV export.
                    allowsZeroAmount: true,
                    builder: &builder,
                    in: database
                )
            }
            writes.messages.append(contentsOf: payeeResolution.messages)
            writes.messages.append(contentsOf: transactionMessages)
            writes.insertedIDsByAccount[accountID, default: []].append(transactionID)
            writes.insertedCount += 1
        }
        return writes
    }

    private static func importInsertDraft(
        candidate: BankSyncReconciliation.Candidate,
        accountID: String,
        payeeID: String?,
        sortOrder: Double,
        accountIsOffBudget: Bool,
        options: ImportReconcileOptions
    ) throws -> TransactionDraft {
        guard let date = BankSyncAmounts.date(fromDayID: candidate.dayID) else {
            throw LocalFirstError.invalidLocalWrite("missing bank sync download")
        }
        var draft = TransactionDraft(
            accountID: accountID,
            date: date,
            amountMinorUnits: candidate.amountMinorUnits,
            payeeID: payeeID,
            payeeName: candidate.payeeName ?? "",
            categoryID: accountIsOffBudget ? nil : candidate.categoryID,
            notes: candidate.notes,
            // `trans.cleared ?? defaultCleared` (sync.ts).
            cleared: candidate.clearedIsExplicit ? candidate.cleared : options.defaultCleared,
            isTransfer: false
        )
        draft.importedPayee = candidate.importedPayee
        draft.importedID = candidate.financialID
        draft.sortOrder = sortOrder
        draft.scheduleID = candidate.scheduleID
        if candidate.isSplit {
            draft.splits = candidate.splits.map {
                TransactionSplitDraft(
                    id: nil,
                    categoryID: accountIsOffBudget ? nil : $0.categoryID,
                    categoryName: nil,
                    amountMinorUnits: $0.amountMinorUnits,
                    payeeID: $0.payeeID,
                    notes: $0.notes,
                    sortOrder: $0.sortOrder
                )
            }
        }
        return draft
    }

    /// A row with no payee text stays payee-less (CSV allows it; Bank Sync
    /// rejects such a row before it becomes a candidate).
    private static func resolveReconcileInsertPayee(
        candidate: BankSyncReconciliation.Candidate,
        resolvedPayeeIDs: inout [String: String],
        knownPayees: inout [ActualPayee]?,
        database: BudgetDatabase,
        builder: inout LocalFirstSyncMessageBuilder
    ) async throws -> (payeeID: String?, messages: [ActualSyncDecodedMessage]) {
        if let selectedPayeeID = candidate.payeeID, !selectedPayeeID.isEmpty {
            return (selectedPayeeID, [])
        }
        // Splits carry no payee of their own; the parent name drives creation.
        return try await resolveReconcilePayee(
            named: candidate.payeeName ?? "",
            resolvedPayeeIDs: &resolvedPayeeIDs,
            knownPayees: &knownPayees,
            database: database,
            builder: &builder
        )
    }

    /// Finds the payee by case-insensitive name or creates it, once per name
    /// for the whole import.
    private static func resolveReconcilePayee(
        named name: String,
        resolvedPayeeIDs: inout [String: String],
        knownPayees: inout [ActualPayee]?,
        database: BudgetDatabase,
        builder: inout LocalFirstSyncMessageBuilder
    ) async throws -> (payeeID: String?, messages: [ActualSyncDecodedMessage]) {
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return (nil, [])
        }
        let key = name.lowercased()
        if let cachedID = resolvedPayeeIDs[key] {
            return (cachedID, [])
        }
        if knownPayees == nil { knownPayees = try await PayeeSQL.fetchPayees(in: database) }
        let resolution = try await TransactionCreationSQL.resolveOrCreatePayeeMessages(
            selectedPayeeID: nil,
            payeeName: name,
            knownPayees: knownPayees,
            builder: &builder,
            in: database
        )
        resolvedPayeeIDs[key] = resolution.payeeID
        return resolution
    }
}
