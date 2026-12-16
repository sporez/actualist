import CryptoKit
import Foundation

@MainActor
final class WalletImportWorkflows: WalletImportRepositoryProtocol {
    private unowned let store: LocalFirstActualStore

    private let client: any WalletFinanceClient

    init(store: LocalFirstActualStore, client: any WalletFinanceClient = SystemWalletFinanceClient()) {
        self.store = store
        self.client = client
    }

    var isAvailable: Bool { client.isAvailable }
    var generation: Int { store.budgetSessionGeneration }
    var server: String? { store.openedServerURLString }

    private func scope(_ budgetID: String) throws -> String {
        guard let server = store.openedServerURLString, !server.isEmpty,
              let file = store.openedCloudFileID, let node = store.openedNodeID else {
            throw LocalFirstError.missingServerURL
        }
        let identity = try JSONEncoder().encode([ActualServerURLNormalizer.normalize(server), file, budgetID, node])
        return Data(SHA256.hash(data: identity)).base64EncodedString()
    }

    func snapshot(budgetID: String) async throws -> WalletLinkSnapshot {
        let database = try store.requireDatabase(for: budgetID)
        let generation = generation
        let key = try scope(budgetID)
        let links = try await WalletLinkSQL.links(scope: key, in: database)
        let accounts = try await AccountSQL.fetchAccounts(in: database)
        let currency = try await BudgetCurrencySQL.fetchBudgetCurrency(in: database)
        try store.requireSyncSession(database: database, budgetID: budgetID, generation: generation)
        guard try scope(budgetID) == key else { throw CancellationError() }
        return WalletLinkSnapshot(links: links, destinations: accounts.filter { !$0.closed }, currency: currency)
    }

    func sharedAccounts(requestAccess: Bool) async throws -> [WalletAccount] {
        guard isAvailable else { throw WalletAccessError.unavailable }
        do {
            return try await client.accounts(requestAccess: requestAccess)
        } catch let error as WalletAccessError {
            throw error
        } catch {
            if error.isCancellation { throw CancellationError() }
            throw WalletAccessError.failed
        }
    }

    func link(_ links: [WalletLink], budgetID: String, generation: Int) async throws {
        let database = try store.requireDatabase(for: budgetID)
        let key = try scope(budgetID)
        let shared = try await sharedAccounts(requestAccess: false)
        guard !links.isEmpty, links.allSatisfy({ shared.contains($0.source) }) else {
            throw WalletAccessError.accountChanged
        }
        try store.requireSyncSession(database: database, budgetID: budgetID, generation: generation)
        guard try scope(budgetID) == key else { throw CancellationError() }
        try await WalletLinkSQL.save(links, scope: key, in: database)
    }

    func unlink(_ link: WalletLink, budgetID: String, generation: Int) async throws {
        let database = try store.requireDatabase(for: budgetID)
        try store.requireSyncSession(database: database, budgetID: budgetID, generation: generation)
        try await WalletLinkSQL.remove(link, scope: scope(budgetID), in: database)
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
        _ = try await database.commitLocalSyncMessagesAndEnqueue(
            writes.messages,
            expectedAbsentImportedIDs: ImportedIDAbsence(
                accountID: accountID,
                importedIDs: inserts.compactMap(\.financialID)
            ),
            expectedMatchedRows: MatchedRowsUnchanged(
                accountID: accountID,
                reviewed: outcome.reviewedRows
            )
        )

        // A pending refresh invalidates the feed caches; the import itself
        // is complete and not repeatable, so its summary never reports it.
        _ = await store.finishDurableTransactionWrite(
            database: database,
            budgetID: budgetID,
            generation: generation,
            accountIDs: Array(writes.affectedAccountIDs)
        )
        return result
    }
}
