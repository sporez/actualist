import Foundation

/// Transaction CSV export and file import. The store owns it and injects it as the
/// export and import repositories.
@MainActor
final class TransactionCSVWorkflows {
    // The store creates this lazily and keeps it for its whole life, so the
    // store outlives every holder of it.
    private unowned let store: LocalFirstActualStore

    init(store: LocalFirstActualStore) {
        self.store = store
    }
}

extension TransactionCSVWorkflows: TransactionCSVExportRepositoryProtocol {
    func exportTransactionsCSV(_ request: TransactionCSVExportRequest) async throws -> TransactionCSVExport {
        try Task.checkCancellation()
        let opening = try BudgetSession.require(store.session, for: request.budgetID)
        let database = opening.database
        let rows = try await TransactionCSVExportSQL.fetchTransactionCSVExportRows(
            accountID: request.accountID,
            query: request.query,
            in: database
        )
        try Task.checkCancellation()
        guard store.session === opening,
              store.ownsSyncSession(database: database, budgetID: request.budgetID) else {
            throw CancellationError()
        }
        let export = await TransactionCSVEncoder().encode(rows)
        guard store.session === opening else { throw CancellationError() }
        return export
    }
}

/// File import prepare/apply. Prepare is read-only: parse, all-or-nothing
/// validation, then the shared import reconcile (rules, matching) for review.
/// Apply receives the decided rows and writes them through the same shared step
/// as Bank Sync (`ImportReconcileSteps.importReconcileWrites`) in one atomic commit, with the
/// review's preconditions re-checked inside it. There is no second
/// reconcile implementation and no wallet or bank-sync routing.
extension TransactionCSVWorkflows: TransactionCSVImportRepositoryProtocol {
    func prepareTransactionCSVImport(
        _ request: TransactionCSVImportPreparationRequest
    ) async throws -> TransactionCSVImportReview {
        try Task.checkCancellation()
        let opening = try BudgetSession.require(store.session, for: request.budgetID)
        let database = opening.database
        let generation = opening.generation

        if let expected = request.sessionGeneration, generation != expected { throw CancellationError() }
        let format = TransactionImportFormat(fileName: request.fileName)
        let settings: ImportSettings
        if var chosen = request.settings {
            chosen.format = format
            settings = chosen
        } else {
            let preferences = try await database.importPreferences(
                keys: ImportSettings.preferenceKeys(accountID: request.accountID, format: format)
            )
            settings = .saved(preferences: preferences, accountID: request.accountID, fileName: request.fileName)
        }
        let prepared: (rows: [TransactionCSVImportRow], configuration: TransactionCSVConfiguration)
        do {
            prepared = try await TransactionCSVImportPipeline.prepare(
                from: request.data, settings: settings, generation: generation
            )
        } catch {
            try store.requireSyncSession(database: database, budgetID: request.budgetID, generation: generation)
            throw error
        }
        try store.requireSyncSession(database: database, budgetID: request.budgetID, generation: generation)
        let rows = prepared.rows

        let payees = try await PayeeSQL.fetchPayees(orderedForPicker: false, in: database)
        let categories = try await database.importCategoryList()
        let accountIsOffBudget = try await AccountSQL.accountIsOffBudget(request.accountID, in: database)
        let payeeNames = try await PayeeSQL.listedPayeeNames(in: database)
        let accounts = try await AccountSQL.fetchAccounts(in: database)
        let sameSide = Set(accounts.filter { $0.offbudget == accountIsOffBudget }.map(\.id))
        let options = settings.reconcileOptions
        let lookup = TransactionImportEngine.lookup(payees: payees, categories: categories)
        var liveTransfers = Set<String>()
        for id in lookup.transferPayeeIDs {
            if try await TransferSQL.transferAccountID(ifPayee: id, in: database) != nil {
                liveTransfers.insert(id)
            }
        }
        let candidates = TransactionCSVImportCandidates.candidates(
            rows: rows,
            lookup: lookup,
            options: options
        )
        let previews = try await RulePreviewSQL.previewRules(
            for: candidates.map { ImportReconcileProjection.previewDraft(for: $0, accountID: request.accountID) },
            dateTimeZone: ImportReconcileProjection.ruleDateTimeZone,
            in: database
        )
        guard previews.count == candidates.count else {
            throw LocalFirstError.invalidLocalWrite("missing import rule preview")
        }
        let projection = ImportReconcileProjection.project(
            candidates: candidates,
            previews: previews,
            accountID: request.accountID,
            accountIsOffBudget: accountIsOffBudget
        )
        if let moved = projection.movedSources.first {
            throw TransactionCSVImportError.unsupportedAccountMove(line: rows[moved].sourceLine)
        }
        let importedIDs = Set(candidates.compactMap(\.financialID))
        let unmergedOwners: [String: Set<String>] = options.mergeExisting || importedIDs.isEmpty ? [:] :
            try await TransactionImportSQL.importedIDOwners(importedIDs, accountID: request.accountID, in: database)
        let reconciled = try await ImportReconcileSteps.reconcileProjectedImport(
            database: database,
            accountID: request.accountID,
            accountIsOffBudget: accountIsOffBudget,
            importedIDs: importedIDs,
            projected: projection.candidates,
            options: options
        )

        guard store.session === opening,
              store.ownsSyncSession(database: database, budgetID: request.budgetID, generation: generation) else {
            throw CancellationError()
        }
        return TransactionCSVImportReview(
            rows: TransactionImportEngine.reviewRows(
                rows: rows,
                projection: projection,
                reconciled: reconciled,
                transferPayeeIDs: liveTransfers,
                unmergedOwners: unmergedOwners
            ),
            sessionGeneration: generation,
            configuration: prepared.configuration,
            payeeNames: payeeNames,
            categoryNames: Dictionary(uniqueKeysWithValues: categories.map { ($0.id, $0.name) }),
            sameSideTransfers: Set(payees.compactMap { payee in
                guard let id = payee.transferAccount, sameSide.contains(id) else { return nil }
                return payee.id
            })
        )
    }

    func applyTransactionCSVImport(
        _ request: TransactionCSVImportApplyRequest
    ) async throws -> TransactionCSVImportApplyResult {
        try Task.checkCancellation()
        let database = try store.requireDatabase(for: request.budgetID)
        try store.requireSyncSession(
            database: database,
            budgetID: request.budgetID,
            generation: request.sessionGeneration
        )

        let (inserts, matches, owners) = TransactionImportEngine.writePlan(for: request.rows)
        guard !inserts.isEmpty || !matches.isEmpty else {
            return TransactionCSVImportApplyResult(insertedCount: 0, updatedCount: 0)
        }

        let accountIsOffBudget = try await AccountSQL.accountIsOffBudget(request.accountID, in: database)
        var builder = LocalFirstSyncMessageBuilder()
        // Pinned Actual stamps inserted rows with a descending sort_order from
        // Date.now() so file order survives on display.
        let sortOrderBase = Date().timeIntervalSince1970 * 1_000
        let writes = try await ImportReconcileSteps.importReconcileWrites(
            database: database,
            accountID: request.accountID,
            accountIsOffBudget: accountIsOffBudget,
            updates: matches.map { (update: $0.update, existing: $0.existing) },
            inserts: inserts,
            options: request.settings?.reconcileOptions ?? .csv,
            sortOrder: { sortOrderBase - Double($0) },
            builder: &builder
        )
        try store.requireSyncSession(
            database: database,
            budgetID: request.budgetID,
            generation: request.sessionGeneration
        )
        let change: BudgetDataChange
        do {
            change = try await database.commitTransactionCSVImport(
                accountID: request.accountID,
                messages: writes.messages,
                matches: matches,
                reviewedImportedIDs: owners,
                settings: request.settings,
                builder: builder
            ).change
        } catch LocalFirstError.importedTransactionConflict {
            // Another writer imported one of these ids after the review.
            throw TransactionCSVImportError.reviewChanged
        }
        // The import is committed and cannot be repeated, so it finishes on the
        // durable tail; a pending refresh never turns it into a failure.
        _ = await store.finishDurableWrite(
            database: database,
            budgetID: request.budgetID,
            generation: request.sessionGeneration,
            change: change.adding(accountIDs: writes.affectedAccountIDs)
        )
        return TransactionCSVImportApplyResult(
            insertedCount: writes.insertedCount,
            updatedCount: writes.updatedCount
        )
    }
}
