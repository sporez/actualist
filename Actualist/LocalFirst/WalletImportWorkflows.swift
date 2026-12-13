import Foundation

@MainActor
final class WalletImportWorkflows: WalletImportRepositoryProtocol {
    private unowned let store: LocalFirstActualStore

    init(store: LocalFirstActualStore) {
        self.store = store
    }

    /// Wallet uses the synced-account match (`reconcileTransactions` in
    /// sync.ts). A new device's ID can still match the same purchase by
    /// amount and date. Import rules never teach a category.
    ///
    /// Retry once if a concurrent writer imports the same ID or changes a
    /// matched row between the read and commit.
    func importWalletTransactions(
        _ candidates: [WalletTransactionCandidate],
        intoAccountID accountID: String,
        budgetID: String
    ) async throws -> WalletTransactionImportResult {
        do {
            return try await importWalletTransactionsOnce(
                candidates, intoAccountID: accountID, budgetID: budgetID, attempt: 1
            )
        } catch LocalFirstError.importedTransactionConflict {
            return try await importWalletTransactionsOnce(
                candidates, intoAccountID: accountID, budgetID: budgetID, attempt: 2
            )
        }
    }

    private func importWalletTransactionsOnce(
        _ walletCandidates: [WalletTransactionCandidate],
        intoAccountID accountID: String,
        budgetID: String,
        attempt: Int
    ) async throws -> WalletTransactionImportResult {
        guard !accountID.isEmpty else {
            throw LocalFirstError.invalidLocalWrite("missing account")
        }
        let database = try store.requireDatabase(for: budgetID)
        let generation = store.budgetSessionGeneration
        let accountIsOffBudget = try await AccountSQL.accountIsOffBudget(accountID, in: database)
        let payees = try await PayeeSQL.fetchPayees(in: database)
        let payeeIDsByName = ImportReconcileSteps.payeeIDsByName(payees)
        let candidates = walletCandidates.map {
            WalletTransactionMapper.reconcileCandidate(
                from: $0,
                payeeID: payeeIDsByName[$0.payeeName.lowercased()]
            )
        }
        // Wallet days are local calendar days, so rules read them in the device's zone.
        let previews = try await RulePreviewSQL.previewRules(
            for: candidates.map { ImportReconcileProjection.previewDraft(for: $0, accountID: accountID) },
            dateTimeZone: .autoupdatingCurrent,
            in: database
        )
        guard previews.count == candidates.count else {
            throw LocalFirstError.invalidLocalWrite("missing import rule preview")
        }
        let projection = ImportReconcileProjection.project(
            candidates: candidates,
            previews: previews,
            accountID: accountID,
            accountIsOffBudget: accountIsOffBudget
        )
        let outcome = try await ImportReconcileSteps.reconcileProjectedImport(
            database: database,
            accountID: accountID,
            accountIsOffBudget: accountIsOffBudget,
            candidateDayIDs: candidates.map(\.dayID),
            importedIDs: Set(candidates.compactMap(\.financialID)),
            projected: projection.candidates,
            options: .bankSync
        )

        let existingByID = Dictionary(
            outcome.existing.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }
        )
        let matched = try outcome.matchedUpdates.map { update in
            guard let existing = existingByID[update.existingID] else {
                throw LocalFirstError.invalidLocalWrite("missing matched transaction")
            }
            return (update: update, existing: existing)
        }
        let inserts = outcome.plan.inserts
        let unchangedCount = outcome.plan.entries.reduce(0) { count, entry in
            if case .unchanged = entry { return count + 1 }
            return count
        }
        let matchedCount = matched.count + unchangedCount
        let result = WalletTransactionImportResult(
            addedCount: inserts.count,
            matchedCount: matchedCount,
            skippedCount: walletCandidates.count - inserts.count - matchedCount,
            skippedUnsupportedRule: !projection.sourcesWithSkippedRules.isEmpty
        )
        guard !inserts.isEmpty || !matched.isEmpty else {
            return result
        }

        var builder = LocalFirstSyncMessageBuilder()
        let sortOrderBase = Date().timeIntervalSince1970 * 1_000
        let writes = try await ImportReconcileSteps.importReconcileWrites(
            database: database,
            accountID: accountID,
            accountIsOffBudget: accountIsOffBudget,
            updates: matched,
            inserts: inserts,
            options: .bankSync,
            sortOrder: { sortOrderBase + Double($0) },
            builder: &builder
        )
        guard !writes.messages.isEmpty else {
            return result
        }

        #if DEBUG
        await store.testSeams?.walletImportBeforeCommitHook?(attempt)
        #endif
        guard store.ownsSyncSession(database: database, budgetID: budgetID, generation: generation) else {
            throw CancellationError()
        }
        let change = try await database.commitLocalSyncMessagesAndEnqueue(
            writes.messages,
            expectedAbsentImportedIDs: ImportedIDAbsence(
                accountID: accountID,
                importedIDs: inserts.compactMap(\.financialID)
            ),
            expectedMatchedRows: MatchedRowsUnchanged(
                accountID: accountID,
                reviewed: outcome.reviewedRows
            )
        ).change

        // A pending refresh invalidates the feed caches; the import itself
        // is complete and not repeatable, so its summary never reports it.
        _ = await store.finishDurableTransactionWrite(
            database: database,
            budgetID: budgetID,
            generation: generation,
            change: change,
            accountIDs: Array(writes.affectedAccountIDs)
        )
        return result
    }
}
