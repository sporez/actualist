import Foundation

@MainActor
final class BankSyncRequestState {
    /// A new download supersedes the previous review for this account.
    var generationByAccount: [String: UUID] = [:]
    /// Present only for a first sync. Other accounts in this run may commit
    /// transfer legs here before this account saves.
    var firstSyncLegIDsByAccount: [String: Set<String>] = [:]
}

/// Bank Sync on the store, for every provider: link and unlink, applying a
/// reviewed plan, the background run and its last-run record, the settings
/// rows, and the server endpoint bank-sync requests go to. The store owns it;
/// download generations belong to the opening, provider support to the connection.
/// SimpleFIN and Enable Banking have their own collaborators.
@MainActor
final class BankSyncWorkflows: BankSyncRepositoryProtocol {
    // The store creates this lazily and keeps it for its whole life, so the
    // store outlives every holder of it.
    private unowned let store: LocalFirstActualStore

    private let wallet: any WalletImportRepositoryProtocol

    init(store: LocalFirstActualStore, wallet: (any WalletImportRepositoryProtocol)? = nil) {
        self.store = store
        self.wallet = wallet ?? store.walletImport
    }

    var sessionGeneration: Int { store.budgetSessionGeneration }

    func isCurrentSession(budgetID: String, generation: Int) -> Bool {
        sessionGeneration == generation && store.isOpen(budgetID: budgetID)
    }

    enum BankSyncStoreError: LocalizedError, Equatable {
        case staleGeneration
        case unresolvedProblems
        case notLinked
        case notSimpleFINLinked
        /// The link's provider (GoCardless, Pluggy.ai, Akahu) has no download path here.
        case unsupportedProvider
        case serverCannotBankSync
        case notConfigured

        var errorDescription: String? {
            switch self {
            case .staleGeneration:
                return "This Bank Sync download is out of date. Sync again."
            case .unresolvedProblems:
                return "Bank Sync found transactions it could not read."
            case .notLinked:
                return "This account is not linked to a bank."
            case .notSimpleFINLinked:
                return "Only SimpleFIN-linked accounts can sync here."
            case .unsupportedProvider:
                return "This bank provider is not supported."
            case .notConfigured:
                return "Connect SimpleFIN on your server or add a setup token on this device."
            case .serverCannotBankSync:
                return "Link Apple Wallet or set up SimpleFIN or Enable Banking for background sync."
            }
        }
    }

    // MARK: - Link / unlink

    /// loot-core `linkSimpleFinAccount` shape, applied locally as CRDT
    /// messages. Does not auto-download — the deliberate divergence from
    /// Actual web (Decision Log): link first, explicit Sync after.
    func linkBankAccount(
        _ localAccountID: String,
        to remote: SimpleFINRemoteAccount,
        budgetID: String
    ) async throws {
        let opening = try BudgetSession.require(store.session, for: budgetID)
        let database = opening.database
        let walletScope = try? store.walletImport.scope(budgetID)
        var builder = LocalFirstSyncMessageBuilder()
        let messages = try await BankSyncLinkSQL.makeBankSyncLinkMessages(
            accountID: localAccountID,
            remote: remote,
            builder: &builder,
            in: database
        )
        try store.requireSyncSession(database: database, budgetID: budgetID, generation: opening.generation)
        guard (try? store.walletImport.scope(budgetID)) == walletScope else { throw CancellationError() }
        let change = try await BankSyncLinkSQL.commitLink(
            messages, accountID: localAccountID, walletScope: walletScope, in: database
        ).change
        opening.bankSync.generationByAccount[localAccountID] = nil
        await store.finishCommittedWrite(database: database, budgetID: budgetID, change: change)
    }

    /// loot-core `unlinkAccount`: clear a SimpleFIN link's columns and leave
    /// transactions. Other provider metadata is outside this mutation path.
    func unlinkBankAccount(_ localAccountID: String, budgetID: String) async throws {
        let opening = try BudgetSession.require(store.session, for: budgetID)
        let database = opening.database
        let walletScope = try? store.walletImport.scope(budgetID)
        guard let linked = try await BankSyncLinkSQL.bankSyncLinkedAccounts(in: database)
            .first(where: { $0.id == localAccountID }) else {
            throw BankSyncStoreError.notLinked
        }
        guard BankSyncLinkEligibility.isSimpleFIN(syncSource: linked.syncSource) else {
            throw BankSyncStoreError.notSimpleFINLinked
        }
        var builder = LocalFirstSyncMessageBuilder()
        let messages = try await BankSyncLinkSQL.makeBankSyncUnlinkMessages(
            accountID: localAccountID,
            builder: &builder,
            in: database
        )
        try store.requireSyncSession(database: database, budgetID: budgetID, generation: opening.generation)
        guard (try? store.walletImport.scope(budgetID)) == walletScope else { throw CancellationError() }
        let change = try await database.commitLocalSyncMessagesAndEnqueue(messages).change
        opening.bankSync.generationByAccount[localAccountID] = nil
        await store.finishCommittedWrite(database: database, budgetID: budgetID, change: change)
    }

    // MARK: - Apply

    /// Writes a validated plan: opening balance, match updates (with the
    /// split-parent cleared cascade), inserts oldest-first, then
    /// account-balance and completion metadata. Bank Sync does not learn
    /// payee→category rules; Actual's batch update defaults `learnCategories`
    /// to false on this path.
    func applyBankSyncPlan(
        _ plan: BankSyncReview.AccountPlan,
        budgetID: String,
        backgroundNotificationID: String? = nil
    ) async throws -> BankSyncReview.ApplyResult {
        let opening = try BudgetSession.require(store.session, for: budgetID)
        let database = opening.database
        guard opening.bankSync.generationByAccount[plan.link.accountID] == plan.generation else {
            throw BankSyncStoreError.staleGeneration
        }
        guard plan.problems.isEmpty else {
            await recordUnreadableDownloads([plan], budgetID: budgetID)
            throw BankSyncStoreError.unresolvedProblems
        }
        try Task.checkCancellation()

        var builder = LocalFirstSyncMessageBuilder()
        var messages: [ActualSyncDecodedMessage] = []
        var openingBalanceID: String?
        let sortOrderBase = Date().timeIntervalSince1970 * 1_000

        let accountIsOffBudget = try await BankSyncLinkSQL.bankSyncLinkedAccounts(in: database)
            .first { $0.id == plan.link.accountID }?.offbudget ?? false
        if let openingBalance = plan.openingBalance {
            let id = UUID().uuidString
            openingBalanceID = id
            messages.append(contentsOf: try await BankSyncRunSQL.makeBankSyncOpeningBalanceMessages(
                transactionID: id,
                accountID: plan.link.accountID,
                openingBalance: openingBalance,
                onBudget: !accountIsOffBudget,
                sortOrder: sortOrderBase,
                builder: &builder,
                in: database
            ))
        }

        // Only matched updates read existing rows, and only those rows.
        let existingByID = plan.updates.isEmpty ? [:] : Dictionary(
            uniqueKeysWithValues: try await BankSyncMatchSQL.bankSyncExistingRows(
                accountID: plan.link.accountID,
                window: 0...99_999_999,
                ids: Array(Set(plan.updates.map(\.existingID))),
                in: database
            ).map { ($0.id, $0) }
        )
        let matched = try plan.updates.map { update -> (
            update: BankSyncReconciliation.MatchedUpdate,
            existing: BankSyncReconciliation.Existing
        ) in
            guard let existing = existingByID[update.existingID] else {
                throw LocalFirstError.invalidLocalWrite("missing matched transaction")
            }
            return (update: update, existing: existing)
        }
        let writes = try await ImportReconcileSteps.importReconcileWrites(
            database: database,
            accountID: plan.link.accountID,
            accountIsOffBudget: accountIsOffBudget,
            updates: matched,
            inserts: plan.inserts,
            options: .bankSync,
            sortOrder: { sortOrderBase + Double($0 + 1) },
            builder: &builder
        )
        messages.append(contentsOf: writes.messages)
        let insertedCount = writes.insertedCount
        let updatedCount = writes.updatedCount
        let affectedAccountIDs = writes.affectedAccountIDs
        var insertedIDsByAccount = writes.insertedIDsByAccount
        if let openingBalanceID {
            insertedIDsByAccount[plan.link.accountID, default: []].insert(openingBalanceID, at: 0)
        }

        // Completion metadata follows the transaction writes in the same
        // guarded commit. Failed downloads preserve balance and last_sync.
        let stampEpoch: Int64? = plan.durableStatus == .ok
            ? Int64(Date().timeIntervalSince1970 * 1_000)
            : nil
        messages.append(contentsOf: try await BankSyncRunSQL.makeBankSyncCompletionMessages(
            accountID: plan.link.accountID,
            lastSyncEpochMilliseconds: stampEpoch,
            status: plan.durableStatus,
            balanceDisposition: plan.balanceDisposition,
            builder: &builder,
            in: database
        ))

        try Task.checkCancellation()
        guard store.database === database,
              opening.bankSync.generationByAccount[plan.link.accountID] == plan.generation else {
            throw BankSyncStoreError.staleGeneration
        }
        // Consume before awaiting the commit so overlapping runs cannot
        // both apply the same prepared inserts. A failed apply requires a new download.
        opening.bankSync.generationByAccount[plan.link.accountID] = nil
        let firstSyncLegIDs = opening.bankSync.firstSyncLegIDsByAccount.removeValue(forKey: plan.link.accountID)
        let pendingCommit = backgroundNotificationID.map {
            PendingNewTransactionCommit(
                transactionIDsByAccount: insertedIDsByAccount,
                source: .bankSync,
                notificationID: $0
            )
        }
        let change: BudgetDataChange
        do {
            change = try await BankSyncRunSQL.commitBankSyncMessages(
                messages,
                expectedLink: plan.link,
                firstSyncLegIDs: firstSyncLegIDs,
                pendingNewTransactions: pendingCommit,
                expectedAbsentImportedIDs: ImportedIDAbsence(
                    accountID: plan.link.accountID,
                    importedIDs: plan.inserts.compactMap(\.financialID)
                ),
                expectedMatchedRows: MatchedRowsUnchanged(
                    accountID: plan.link.accountID,
                    reviewed: plan.reviewedRows
                ),
                in: database
            ).change
        } catch LocalFirstError.importedTransactionConflict {
            // Another writer imported one of these rows after the plan was
            // reviewed. The generation is consumed, so a new download is required.
            throw BankSyncStoreError.staleGeneration
        }

        for (destination, ids) in insertedIDsByAccount
        where opening.bankSync.generationByAccount[destination] == plan.generation {
            opening.bankSync.firstSyncLegIDsByAccount[destination]?.formUnion(ids)
        }
        let result = BankSyncReview.ApplyResult(
            insertedCount: insertedCount,
            updatedCount: updatedCount,
            unchangedCount: plan.unchangedCount,
            openingBalanceInserted: plan.openingBalance != nil,
            insertedTransactionIDsByAccount: insertedIDsByAccount,
            skippedUnsupportedRule: plan.skippedUnsupportedRule
        )
        // A committed write cannot be reported as though it rolled back.
        if let refreshError = await store.finishCommittedWrite(
            database: database,
            budgetID: budgetID,
            change: change.adding(accountIDs: affectedAccountIDs)
        ) {
            throw BankSyncCommittedRefreshError(result: result, underlyingError: refreshError)
        }
        return result
    }

    // MARK: - Syncs that did not finish

    /// Both providers mark an unreadable account failed without changing
    /// its transactions, balance or last sync.
    func recordUnreadableDownloads(_ plans: [BankSyncReview.AccountPlan], budgetID: String) async {
        guard let opening = try? BudgetSession.require(store.session, for: budgetID) else { return }
        for plan in plans where !plan.problems.isEmpty {
            await recordSyncStatus(
                .failed,
                link: plan.link,
                generation: plan.generation,
                opening: opening
            )
        }
    }

    /// A status-only write for a linked account whose sync did not finish: no
    /// rows, balance or `last_sync`. Best effort: a cancelled run, a newer
    /// download or a relinked account writes nothing, and the caller reports
    /// its own error.
    func recordSyncStatus(
        _ status: ActualBankSyncDurableStatus,
        link: BankSyncLinkIdentity,
        generation: UUID?,
        opening: BudgetSession
    ) async {
        let database = opening.database
        let budgetID = opening.budgetID
        let ownsDownload = {
            !Task.isCancelled && self.store.ownsSyncSession(database: database, budgetID: budgetID, generation: opening.generation)
                && opening.bankSync.generationByAccount[link.accountID] == generation
        }
        guard ownsDownload() else { return }
        var builder = LocalFirstSyncMessageBuilder()
        do {
            let messages = try await BankSyncRunSQL.makeBankSyncCompletionMessages(
                accountID: link.accountID,
                lastSyncEpochMilliseconds: nil,
                status: status,
                balanceDisposition: .preserve,
                builder: &builder,
                in: database
            )
            guard ownsDownload() else { return }
            opening.bankSync.generationByAccount[link.accountID] = nil
            let change = try await BankSyncRunSQL.commitBankSyncMessages(messages, expectedLink: link, in: database).change
            await store.finishCommittedWrite(database: database, budgetID: budgetID, change: change)
        } catch {
            // Stale links and rolled-back status writes have no durable effects.
        }
    }

    // MARK: - Screen reads (Phase 4)

    /// Time kept back from a background run's limit for the work after the
    /// downloads: rules, matching and the commits.
    static let backgroundApplyReserve: Duration = .seconds(3)

    /// Background bank-sync step: download and auto-apply every open
    /// account linked to SimpleFIN or Enable Banking, from the same sources as
    /// Sync All. Runs after a successful background `/sync/sync`; the toggle
    /// is consent to apply without a review sheet. Returns the inserted
    /// transaction IDs per local account so the workflow can feed the
    /// new-transaction notification pipeline (when the alerts toggle is also
    /// on).
    ///
    /// SimpleFIN accounts are left out until a background download is due
    /// (`SimpleFINRequestLimits`), and when neither the server nor a key on
    /// this device can serve them. Enable Banking accounts are skipped for this
    /// wake when `/enablebanking/status` does not say configured. Their requests stop
    /// `backgroundApplyReserve` before `request.timeLimit`; accounts not
    /// reached are left for the next run with nothing stored.
    func backgroundBankSyncApply(
        request: BankSyncBackgroundApplyRequest
    ) async throws -> BankSyncBackgroundApplyResult {
        let budgetID = request.budgetID
        let opening = try BudgetSession.require(store.session, for: budgetID)
        let database = opening.database
        let generation = opening.generation
        let deadline = request.timeLimit.map { ContinuousClock.now.advanced(by: $0 - Self.backgroundApplyReserve) }
        let links = (try? await wallet.snapshot(budgetID: budgetID).syncableLinks) ?? []
        try Task.checkCancellation()
        try store.requireSyncSession(database: database, budgetID: budgetID, generation: generation)
        guard !links.isEmpty, wallet.isAvailable else {
            return try await backgroundRemote(request, opening: opening, deadline: deadline, hasWallet: false)
        }

        // A provider failure or a paced SimpleFIN batch must not suppress
        // Wallet. Preserve committed notifications even if a later link fails.
        let before = try? await BankSyncRunSQL.bankSyncLastRun(in: database)
        var remote = BankSyncBackgroundApplyResult(accountCount: 0, insertedTransactionIDsByAccount: [:])
        var remoteFailure: (any Error)?
        do {
            remote = try await backgroundRemote(request, opening: opening, deadline: deadline, hasWallet: true)
        } catch {
            if error.isCancellation { throw error }
            remoteFailure = error
        }
        try store.requireSyncSession(database: database, budgetID: budgetID, generation: generation)
        let result = try await WalletBankSyncRun.apply(
            links, repository: wallet, budgetID: budgetID, notificationID: request.notificationID, deadline: deadline
        )
        try store.requireSyncSession(database: database, budgetID: budgetID, generation: generation)
        if result.count > 0 || result.failure != nil {
            let last = try? await BankSyncRunSQL.bankSyncLastRun(in: database)
            try store.requireSyncSession(database: database, budgetID: budgetID, generation: generation)
            let current = last == before ? nil : last
            let summary = current?.summary ?? (remoteFailure == nil ? nil : "Bank download failed.")
            await recordBackgroundBankSyncRun(
                result.summary(alongside: summary), failure: current?.failure,
                keepingSimpleFINFailureOf: current == nil ? before : nil, in: opening
            )
        }
        try store.requireSyncSession(database: database, budgetID: budgetID, generation: generation)
        if let remoteFailure { throw remoteFailure }
        if let failure = result.failure { throw failure }
        return BankSyncBackgroundApplyResult(
            accountCount: remote.accountCount + result.count,
            insertedTransactionIDsByAccount: remote.insertedTransactionIDsByAccount.merging(
                result.inserted, uniquingKeysWith: +
            )
        )
    }

    private func backgroundRemote(
        _ request: BankSyncBackgroundApplyRequest, opening: BudgetSession,
        deadline: ContinuousClock.Instant?, hasWallet: Bool
    ) async throws -> BankSyncBackgroundApplyResult {
        let budgetID = request.budgetID
        let database = opening.database
        func requireOpening() throws {
            try store.requireSyncSession(database: database, budgetID: budgetID, generation: opening.generation)
        }
        try requireOpening()
        let openAccountIDs = try await AccountSQL.fetchAccounts(in: database)
            .filter { !$0.closed }
            .map(\.id)
        try requireOpening()
        var linked = try await BankSyncLinkSQL.bankSyncLinkedAccounts(in: database)
            .filter {
                BankSyncProviderKind(syncSource: $0.syncSource) != nil
                    && openAccountIDs.contains($0.id)
            }
        try requireOpening()
        if linked.isEmpty && hasWallet {
            return BankSyncBackgroundApplyResult(accountCount: 0, insertedTransactionIDsByAccount: [:])
        }
        let isEnableBanking = { (account: BankSyncLinkSQL.BankSyncLinkedAccount) in
            BankSyncProviderKind(syncSource: account.syncSource) == .enableBanking
        }
        if linked.contains(where: isEnableBanking) {
            let configured = try await enableBankingIsConfigured(budgetID: budgetID)
            try requireOpening()
            if !configured {
                linked.removeAll(where: isEnableBanking)
                guard !linked.isEmpty else { throw BankSyncStoreError.serverCannotBankSync }
            }
        }
        if linked.isEmpty {
            // Nothing to sync; still say whether anything could.
            var configured = try await store.simpleFIN.support(budgetID: budgetID) == .configured
            try requireOpening()
            if !configured {
                configured = try store.simpleFIN.hasDeviceKey()
            }
            if !configured {
                configured = try await enableBankingIsConfigured(budgetID: budgetID)
                try requireOpening()
            }
            guard configured else {
                throw BankSyncStoreError.serverCannotBankSync
            }
            return BankSyncBackgroundApplyResult(
                accountCount: 0,
                insertedTransactionIDsByAccount: [:]
            )
        }

        let simpleFINAccounts = linked.filter { !isEnableBanking($0) }
        var recordBeforePacing: BankSyncLastRun?
        if !simpleFINAccounts.isEmpty,
           try await !isBackgroundSimpleFINDownloadDue(simpleFINAccounts, in: opening) {
            try requireOpening()
            linked.removeAll { !isEnableBanking($0) }
            // Paced, not refused: the previous run's record stays.
            guard !linked.isEmpty else {
                return BankSyncBackgroundApplyResult(accountCount: 0, insertedTransactionIDsByAccount: [:])
            }
            // The other accounts' result replaces that record; its SimpleFIN failure stays.
            recordBeforePacing = try? await BankSyncRunSQL.bankSyncLastRun(in: database)
        }

        var tally = BankSyncRunTally()
        var insertedTransactionIDsByAccount: [String: [String]] = [:]
        let run: BankSyncDownloadRun
        do {
            try requireOpening()
            run = try await store.bankSyncPlans.downloadBankSyncRun(
                accountIDs: linked.map(\.id),
                budgetID: budgetID,
                omitsUnconfiguredSimpleFIN: true,
                beforeSimpleFINRequest: {
                    try await BankSyncRunSQL.saveSimpleFINBackgroundAttempt(Date(), in: database)
                },
                enableBankingDeadline: deadline
            )
            try requireOpening()
            if run.omittedSimpleFIN {
                linked.removeAll { !isEnableBanking($0) }
            }
            let plans = run.plans
            if !plans.isEmpty, !plans.contains(where: \.problems.isEmpty) {
                await recordUnreadableDownloads(plans, budgetID: budgetID)
                throw BankSyncStoreError.unresolvedProblems
            }

            for initial in run.saveOrder(plans) {
                let plan = try await run.reconcile?(initial) ?? initial
                try requireOpening()
                let result: BankSyncReview.ApplyResult
                do {
                    result = try await applyBankSyncPlan(
                        plan,
                        budgetID: budgetID,
                        backgroundNotificationID: request.notificationID
                    )
                } catch BankSyncStoreError.unresolvedProblems {
                    try requireOpening()
                    tally.recordSkipped()
                    continue
                } catch let error as BankSyncCommittedRefreshError {
                    tally.record(error.result, skipped: plan.durableStatus != .ok)
                    throw error
                }
                tally.record(result, skipped: plan.durableStatus != .ok)
                try requireOpening()
                for (accountID, transactionIDs) in result.insertedTransactionIDsByAccount {
                    insertedTransactionIDsByAccount[accountID, default: []].append(contentsOf: transactionIDs)
                }
            }
        } catch {
            await recordBackgroundBankSyncRun(
                tally.stoppedSummary(totalCount: linked.count)
                    ?? (error.isCancellation ? nil : BankSyncRunTally.nothingSavedSummary),
                keepingSimpleFINFailureOf: recordBeforePacing,
                in: opening
            )
            throw error
        }
        // Nothing could serve SimpleFIN, and no other account was in the run.
        guard !linked.isEmpty else {
            await recordBackgroundBankSyncRun(BankSyncRunTally.nothingSavedSummary, in: opening)
            throw BankSyncStoreError.serverCannotBankSync
        }
        let outcome = tally.completedOutcome(plans: run.plans, simpleFINFailed: run.simpleFINFailure != nil)
        await recordBackgroundBankSyncRun(
            outcome.summary,
            failure: outcome.failure,
            keepingSimpleFINFailureOf: recordBeforePacing,
            in: opening
        )
        try requireOpening()
        // The Enable Banking accounts are saved; the step still reports the SimpleFIN failure.
        if let failure = run.simpleFINFailure { throw failure }
        return BankSyncBackgroundApplyResult(
            accountCount: linked.count,
            insertedTransactionIDsByAccount: insertedTransactionIDsByAccount
        )
    }

    private func isBackgroundSimpleFINDownloadDue(
        _ accounts: [BankSyncLinkSQL.BankSyncLinkedAccount],
        in opening: BudgetSession
    ) async throws -> Bool {
        let database = opening.database
        let attempt = try await BankSyncRunSQL.simpleFINBackgroundAttempt(in: database)
        try store.requireSyncSession(database: database, budgetID: opening.budgetID, generation: opening.generation)
        return SimpleFINRequestLimits.isBackgroundDownloadDue(
            lastSyncEpochMilliseconds: accounts.map { $0.lastSync.flatMap { Int64($0) } },
            lastAttempt: attempt,
            interval: SimpleFINRequestLimits.backgroundInterval(
                preference: try await BankSyncRunSQL.bankSyncIntervalPreference(in: database)
            ),
            now: Date()
        )
    }

    /// `/enablebanking/status` said configured. Any other answer, or a
    /// failed probe, skips Enable Banking for this run.
    private func enableBankingIsConfigured(budgetID: String) async throws -> Bool {
        do {
            return try await store.enableBanking.support(budgetID: budgetID) == .configured
        } catch where !error.isCancellation {
            return false
        }
    }

    /// Written to the database the run started on, so a budget switch
    /// mid-run cannot attach the summary to another budget. The record is
    /// display-only; failing to save it must not fail the bank step.
    private func recordBackgroundBankSyncRun(
        _ summary: String?,
        failure: BankSyncWholeRequestFailure? = nil,
        keepingSimpleFINFailureOf previous: BankSyncLastRun? = nil,
        in opening: BudgetSession
    ) async {
        let database = opening.database
        guard let summary, store.ownsSyncSession(
            database: database, budgetID: opening.budgetID, generation: opening.generation
        ) else { return }
        let kept = BankSyncRunTally.keepingSimpleFINFailure(of: previous, in: summary)
        try? await BankSyncRunSQL.saveBankSyncLastRun(BankSyncLastRun(
            finishedAt: Date(),
            trigger: .background,
            summary: kept.summary,
            failure: failure ?? kept.failure
        ), in: database)
    }

    // MARK: - Last run

    func bankSyncLastRun(budgetID: String) async throws -> BankSyncLastRun? {
        let opening = try BudgetSession.require(store.session, for: budgetID)
        let run = try await BankSyncRunSQL.bankSyncLastRun(in: opening.database)
        try store.requireSyncSession(database: opening.database, budgetID: budgetID, generation: opening.generation)
        return run
    }

    func bankSyncDiagnosticSnapshot() async -> BankSyncDiagnosticSnapshot? {
        guard let opening = store.session else { return nil }
        let snapshot = await BankSyncDiagnosticSnapshot.load(from: opening.database)
        guard !Task.isCancelled, store.ownsSyncSession(
            database: opening.database, budgetID: opening.budgetID, generation: opening.generation
        ) else { return nil }
        return snapshot
    }

    func recordBankSyncLastRun(_ run: BankSyncLastRun, budgetID: String) async throws {
        try await BankSyncRunSQL.saveBankSyncLastRun(run, in: store.requireDatabase(for: budgetID))
    }

    /// Foreground/test convenience remains silent; only the background
    /// workflow supplies notification consent and a durable request identity.
    func backgroundBankSyncApply(budgetID: String) async throws -> BankSyncBackgroundApplyResult {
        try await backgroundBankSyncApply(request: .init(budgetID: budgetID, notificationID: nil))
    }

    func bankSyncAccountRows(budgetID: String) async throws -> [BankSyncAccountStatusRow] {
        let opening = try BudgetSession.require(store.session, for: budgetID)
        let database = opening.database
        let accounts = try await AccountSQL.fetchAccounts(in: database).filter { !$0.closed }
        let linked = try await BankSyncLinkSQL.bankSyncLinkedAccounts(in: database)
        try store.requireSyncSession(database: database, budgetID: budgetID, generation: opening.generation)
        let linkedByID = Dictionary(uniqueKeysWithValues: linked.map { ($0.id, $0) })
        return accounts.map { account in
            let link = linkedByID[account.id]
            return BankSyncAccountStatusRow(
                id: account.id,
                name: account.name,
                isLinked: link != nil,
                syncSource: link?.syncSource,
                remoteAccountID: link?.remoteAccountID,
                lastSyncEpochMilliseconds: link?.lastSync.flatMap { Int64($0) },
                durableStatus: link?.bankSyncStatus
            )
        }
    }

    // MARK: - Context

    /// Where the open budget's bank-sync requests go, and with which token.
    struct BankSyncServerEndpoint {
        let url: URL
        let role: ActualServerEndpointRole
        let fileID: String
        let token: String
    }

    /// The primary server, or the fallback while the primary is known to be
    /// unreachable. Every bank-sync provider uses the same endpoint.
    func bankSyncServerEndpoint(budgetID: String) throws -> BankSyncServerEndpoint {
        _ = try store.requireDatabase(for: budgetID)
        let endpoint = try bankSyncRoute()
        guard let fileID = store.openedCloudFileID else {
            throw LocalFirstError.missingBudgetFileID
        }
        let token = try store.keychain.readActualSyncToken()
        guard let token else {
            throw LocalFirstError.missingSyncToken
        }
        return BankSyncServerEndpoint(url: endpoint.url, role: endpoint.role, fileID: fileID, token: token)
    }

    /// Server-wide routes also use this selection, even without a cloud file ID.
    func bankSyncRoute() throws -> (url: URL, role: ActualServerEndpointRole) {
        guard let urlString = store.openedServerURLString, !urlString.isEmpty,
              let url = URL(string: urlString) else {
            throw LocalFirstError.missingServerURL
        }
        let endpoints = store.failoverEndpoints(for: urlString)
        if let primary = endpoints.primary, let fallback = endpoints.fallback,
           store.shouldSkipPrimary(primary: primary, fallback: fallback) {
            return (fallback, .fallback)
        }
        return (url, .primary)
    }
}

/// The production conformer of the background workflow's bank-sync step seam.
extension BankSyncWorkflows: BackgroundBankSyncApplying {}
