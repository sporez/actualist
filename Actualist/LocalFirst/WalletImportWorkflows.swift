import CryptoKit
import Foundation
import Observation

@MainActor
@Observable
final class WalletLinkCacheState {
    fileprivate(set) var value: (scope: String, links: [WalletLink], currency: BudgetCurrency)?
    @ObservationIgnored fileprivate var activeLinks: Set<UUID> = []
    @ObservationIgnored fileprivate var reads = CacheReadOrder()
}

@MainActor
@Observable
final class WalletImportWorkflows: WalletImportRepositoryProtocol, BudgetCacheOwner {
    private unowned let store: LocalFirstActualStore

    private let client: any WalletFinanceClient

    init(store: LocalFirstActualStore, client: any WalletFinanceClient = SystemWalletFinanceClient()) {
        self.store = store
        self.client = client
    }

    private(set) var linkRevision = 0
    var isAvailable: Bool { client.isAvailable }
    var generation: Int { store.budgetSessionGeneration }
    var server: String? { store.openedServerURLString }

    func scope(_ budgetID: String) throws -> String {
        guard let server = store.openedServerURLString, !server.isEmpty,
              let file = store.openedCloudFileID, let node = store.openedNodeID else {
            throw LocalFirstError.missingServerURL
        }
        let identity = try JSONEncoder().encode([ActualServerURLNormalizer.normalize(server), file, budgetID, node])
        return Data(SHA256.hash(data: identity)).base64EncodedString()
    }

    func cachedLinks(budgetID: String) -> (links: [WalletLink], currency: BudgetCurrency, isAvailable: Bool)? {
        guard let opening = store.session, opening.budgetID == budgetID,
              let value = opening.walletLinks.value, !value.links.isEmpty,
              value.scope == (try? scope(budgetID)) else { return nil }
        return (value.links, value.currency, isAvailable)
    }

    /// Launch warmup can precede server binding, and an unchanged pull refreshes no caches.
    func warmLinksIfNeeded(budgetID: String) async throws {
        let opening = try BudgetSession.require(store.session, for: budgetID)
        guard let key = try? scope(budgetID), opening.walletLinks.value?.scope != key else { return }
        try await publishLinks(in: opening)
    }

    func invalidateCaches(_ caches: Set<BudgetCache>, in opening: BudgetSession) {
        opening.walletLinks.reads.invalidate()
        opening.walletLinks.value = nil
    }

    func refreshCaches(
        _ caches: Set<BudgetCache>, after change: BudgetDataChange, database: BudgetDatabase, budgetID: String
    ) async throws {
        let opening = try BudgetSession.require(store.session, for: budgetID)
        try store.requireSyncSession(database: database, budgetID: budgetID, generation: opening.generation)
        try await publishLinks(in: opening, clearOnFailure: true)
    }

    func publishLinks(in opening: BudgetSession, clearOnFailure: Bool = false) async throws {
        let budgetID = opening.budgetID
        let database = opening.database
        try store.requireSyncSession(database: database, budgetID: budgetID, generation: opening.generation)
        // A cached budget may open before its server is bound. There is no Wallet scope yet.
        guard let key = try? scope(budgetID) else { return }
        let cache = opening.walletLinks
        let ticket = cache.reads.begin()
        let value: (links: [WalletLink], currency: BudgetCurrency)?
        do {
            value = try await WalletLinkSQL.links(scope: key, in: database)
        } catch where !error.isCancellation {
            // Warmup is best effort. A durable change makes the previous value stale,
            // but a damaged link must not interrupt the remaining cache owners.
            guard clearOnFailure else { return }
            value = nil
        }
        #if DEBUG
        await store.testSeams?.readPublicationHook?(.walletLinks)
        #endif
        try store.requireSyncSession(database: database, budgetID: budgetID, generation: opening.generation)
        guard try scope(budgetID) == key else { throw CancellationError() }
        guard cache.reads.accept(ticket) else { return }
        cache.value = value.map { (key, $0.links, $0.currency) }
    }

    func snapshot(budgetID: String) async throws -> WalletLinkSnapshot {
        let opening = try BudgetSession.require(store.session, for: budgetID)
        let database = opening.database
        let key = try scope(budgetID)
        let value = try await WalletLinkSQL.links(scope: key, in: database)
        try store.requireSyncSession(database: database, budgetID: budgetID, generation: opening.generation)
        let accounts = try await AccountSQL.fetchAccounts(in: database)
        try store.requireSyncSession(database: database, budgetID: budgetID, generation: opening.generation)
        guard try scope(budgetID) == key else { throw CancellationError() }
        return WalletLinkSnapshot(links: value.links, destinations: accounts.filter { !$0.closed }, currency: value.currency)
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
        let change = try await WalletLinkSQL.save(links, scope: key, in: database)
        await finishLocalChange(
            change, database: database, budgetID: budgetID, generation: generation, scope: key, membership: true
        )
    }

    func unlink(_ link: WalletLink, budgetID: String, generation: Int) async throws {
        let database = try store.requireDatabase(for: budgetID)
        try store.requireSyncSession(database: database, budgetID: budgetID, generation: generation)
        let key = try scope(budgetID)
        let change = try await WalletLinkSQL.remove(link, scope: key, in: database)
        await finishLocalChange(
            change, database: database, budgetID: budgetID, generation: generation, scope: key, membership: true
        )
    }

    /// Link edits and sync receipts without messages are durable but have no outbox work.
    private func finishLocalChange(
        _ change: BudgetDataChange, database: BudgetDatabase, budgetID: String, generation: Int,
        scope key: String, membership: Bool = false
    ) async {
        guard !change.isEmpty else { return }
        _ = await store.finishDurableCommit(
            database: database, budgetID: budgetID, change: change,
            flushes: false, invalidatesFeedCachesOnFailure: false,
            requireSession: { [self] in
                try store.requireSyncSession(database: database, budgetID: budgetID, generation: generation)
                guard try scope(budgetID) == key else { throw CancellationError() }
            },
            reload: { [self] in
                if membership { linkRevision &+= 1 }
                try await store.cacheCoherence.apply(change, database: database, budgetID: budgetID)
            }
        )
    }

    private struct Download {
        let link: WalletLink
        let scope: String
        let through: Date
        let importPending: Bool
        let currentBalance: Int?
        let notificationID: String?
    }

    private func requireAccess(_ account: WalletAccount) async throws {
        let shared = try await sharedAccounts(requestAccess: false)
        guard shared.contains(where: {
            $0.id == account.id && $0.currency == account.currency && $0.isLiability == account.isLiability
        }) else { throw WalletAccessError.accountChanged }
    }

    func sync(
        _ requested: WalletLink, budgetID: String, notificationID: String? = nil
    ) async throws -> BankSyncReview.ApplyResult {
        let opening = try BudgetSession.require(store.session, for: budgetID)
        let database = opening.database
        let generation = opening.generation
        let key = try scope(budgetID)
        let through = Date()
        guard opening.walletLinks.activeLinks.insert(requested.id).inserted else { throw BankSyncWorkflows.BankSyncStoreError.staleGeneration }
        defer { opening.walletLinks.activeLinks.remove(requested.id) }
        let link = try await WalletLinkSQL.consent(requested, scope: key, in: database)
        func validateSession() throws {
            try Task.checkCancellation()
            try store.requireSyncSession(database: database, budgetID: budgetID, generation: generation)
            guard try scope(budgetID) == key else { throw CancellationError() }
        }
        do {
            try validateSession()
            try await requireAccess(link.source)
            try validateSession()
            try await WalletLinkSQL.validate(link, scope: key, in: database)
            try validateSession()
            // FinanceKit can publish a booking with an arbitrarily old purchase
            // date and no postedDate. Replay the authorized interval, including
            // pending rows skipped on earlier runs. lastSync is display-only.
            let fields = try await client.transactions(for: link.source, since: link.cutoff, through: through)
            let sourceID = link.source.id.uuidString.lowercased()
            for attempt in 1...2 {
                try validateSession()
                let currency = try await BudgetCurrencySQL.fetchBudgetCurrency(in: database)
                let preferences = try await BankSyncLinkSQL.bankSyncImportPreferences(accountID: link.accountID, in: database)
                let eligible = fields.filter {
                    $0.walletAccountID == sourceID &&
                    $0.transactionDate >= link.cutoff && $0.transactionDate <= through &&
                    (preferences.importPending || $0.status == .booked)
                }
                let candidates = eligible.compactMap { WalletTransactionMapper.map($0, currency: currency) }
                var balance: Int?
                if try await BankSyncLinkSQL.bankSyncOldestLiveTransactionDayID(
                    accountID: link.accountID, todayDayID: "99999999", in: database
                ) == nil {
                    try validateSession()
                    try await WalletLinkSQL.validate(link, scope: key, in: database)
                    try validateSession()
                    balance = try await client.balance(
                        for: link.source, includingPending: candidates.contains { !$0.isCleared }, currency: currency
                    )
                }
                try validateSession()
                let download = Download(
                    link: link, scope: key, through: through, importPending: preferences.importPending,
                    currentBalance: balance, notificationID: notificationID
                )
                do {
                    return try await importWalletTransactionsOnce(
                        candidates, intoAccountID: link.accountID, budgetID: budgetID, attempt: attempt, download: download
                    ).applied
                } catch LocalFirstError.importedTransactionConflict where attempt == 1 {
                    continue
                }
            }
            throw LocalFirstError.importedTransactionConflict
        } catch {
            try validateSession()
            if error.isCancellation { throw CancellationError() }
            let failure = error as? WalletAccessError ?? .failed
            if let change = try? await WalletLinkSQL.recordFailure(failure, for: link, scope: key, in: database) {
                await finishLocalChange(change, database: database, budgetID: budgetID, generation: generation, scope: key)
            }
            throw failure
        }
    }

    #if DEBUG
    /// Existing mapper/reconciliation fixtures exercise the write path without
    /// needing FinanceKit access or manufacturing a persistent authorization.
    func importWalletTransactions(
        _ candidates: [WalletTransactionCandidate],
        intoAccountID accountID: String,
        budgetID: String
    ) async throws -> WalletTransactionImportResult {
        do {
            return try await importWalletTransactionsOnce(
                candidates, intoAccountID: accountID, budgetID: budgetID, attempt: 1, download: nil
            ).summary
        } catch LocalFirstError.importedTransactionConflict {
            return try await importWalletTransactionsOnce(
                candidates, intoAccountID: accountID, budgetID: budgetID, attempt: 2, download: nil
            ).summary
        }
    }
    #endif

    private func importWalletTransactionsOnce(
        _ walletCandidates: [WalletTransactionCandidate],
        intoAccountID accountID: String,
        budgetID: String,
        attempt: Int,
        download: Download?
    ) async throws -> (summary: WalletTransactionImportResult, applied: BankSyncReview.ApplyResult) {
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
                payeeID: $0.payeeName.isEmpty ? nil : payeeIDsByName[$0.payeeName.lowercased()]
            )
        }
        let previews = try await RulePreviewSQL.previewRules(
            for: candidates.map { ImportReconcileProjection.previewDraft(for: $0, accountID: accountID) },
            dateTimeZone: ImportReconcileProjection.ruleDateTimeZone,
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
        if download != nil && !projection.movedSources.isEmpty {
            throw BankSyncWorkflows.BankSyncStoreError.unresolvedProblems
        }
        let outcome = try await ImportReconcileSteps.reconcileProjectedImport(
            database: database,
            accountID: accountID,
            accountIsOffBudget: accountIsOffBudget,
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
        var builder = LocalFirstSyncMessageBuilder()
        let sortOrderBase = Date().timeIntervalSince1970 * 1_000
        var openingID: String?
        var openingBalanceMinorUnits: Int?
        var messages: [ActualSyncDecodedMessage] = []
        if let current = download?.currentBalance,
           let opening = BankSyncReconciliation.openingBalance(
               currentBalanceMinorUnits: current, inserts: inserts,
               earliestDayID: candidates.map(\.dayID).min(), accountHadLiveTransactions: false
           ) {
            let id = UUID().uuidString
            openingID = id
            openingBalanceMinorUnits = opening.amountMinorUnits
            messages = try await BankSyncRunSQL.makeBankSyncOpeningBalanceMessages(
                transactionID: id, accountID: accountID, openingBalance: opening, onBudget: !accountIsOffBudget,
                sortOrder: sortOrderBase, builder: &builder, in: database
            )
        }
        var writes = try await ImportReconcileSteps.importReconcileWrites(
            database: database,
            accountID: accountID,
            accountIsOffBudget: accountIsOffBudget,
            updates: matched,
            inserts: inserts,
            options: .bankSync,
            sortOrder: { sortOrderBase + Double($0 + 1) },
            builder: &builder
        )
        messages.append(contentsOf: writes.messages)
        if let openingID { writes.insertedIDsByAccount[accountID, default: []].insert(openingID, at: 0) }
        let applied = BankSyncReview.ApplyResult(
            insertedCount: writes.insertedCount, updatedCount: writes.updatedCount,
            openingBalanceMinorUnits: openingBalanceMinorUnits, insertedTransactionIDsByAccount: writes.insertedIDsByAccount,
            skippedUnsupportedRule: result.skippedUnsupportedRule
        )
        let absent = ImportedIDAbsence(accountID: accountID, importedIDs: inserts.compactMap(\.financialID))
        let reviewed = MatchedRowsUnchanged(accountID: accountID, reviewed: outcome.reviewedRows)

        #if DEBUG
        if !messages.isEmpty { await store.testSeams?.walletImportBeforeCommitHook?(attempt) }
        #endif
        try Task.checkCancellation()
        try store.requireSyncSession(database: database, budgetID: budgetID, generation: generation)
        let change: BudgetDataChange
        if let download {
            try await requireAccess(download.link.source)
            try store.requireSyncSession(database: database, budgetID: budgetID, generation: generation)
            guard try scope(budgetID) == download.scope else { throw CancellationError() }
            let pending = download.notificationID.map {
                PendingNewTransactionCommit(
                    transactionIDsByAccount: writes.insertedIDsByAccount, source: .bankSync, notificationID: $0
                )
            }
            change = try await WalletLinkSQL.commit(
                messages, link: download.link, scope: download.scope, syncDate: download.through,
                summary: result.summaryText, openingBalance: openingID != nil, importPending: download.importPending,
                absent: absent, matched: reviewed, pending: pending, in: database
            )
            if messages.isEmpty {
                await finishLocalChange(
                    change, database: database, budgetID: budgetID, generation: generation, scope: download.scope
                )
                return (result, applied)
            }
        } else {
            #if DEBUG
            change = try await database.commitLocalSyncMessagesAndEnqueue(
                messages, expectedAbsentImportedIDs: absent, expectedMatchedRows: reviewed
            ).change
            guard !messages.isEmpty else { return (result, applied) }
            #else
            throw WalletAccessError.accountChanged
            #endif
        }

        // A pending refresh invalidates the feed caches; the import itself
        // is complete and not repeatable, so its summary never reports it.
        _ = await store.finishDurableWrite(
            database: database,
            budgetID: budgetID,
            generation: generation,
            change: change.adding(accountIDs: writes.affectedAccountIDs)
        )
        return (result, applied)
    }
}
