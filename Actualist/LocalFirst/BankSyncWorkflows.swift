import Foundation

/// Bank Sync on the store: provider and capability, the device key, link and
/// unlink, applying a reviewed plan, the background run and its last-run
/// record, and the settings rows. The store owns it; the per-account
/// generations and the session cache stay on the store.
@MainActor
final class BankSyncWorkflows {
    // The store creates this lazily and keeps it for its whole life, so the
    // store outlives every holder of it.
    private unowned let store: LocalFirstActualStore

    init(store: LocalFirstActualStore) {
        self.store = store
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
                return "Bank Sync found transactions it could not read. Nothing was saved."
            case .notLinked:
                return "This account is not linked to a bank."
            case .notSimpleFINLinked:
                return "Only SimpleFIN-linked accounts can sync here."
            case .unsupportedProvider:
                return "Only SimpleFIN and Enable Banking accounts can sync here."
            case .notConfigured:
                return "Connect SimpleFIN on your server or add a setup token on this device."
            case .serverCannotBankSync:
                return "Your server does not have SimpleFIN or Enable Banking set up, so Bank Sync cannot run in the background."
            }
        }
    }

    // MARK: - Server capability

    func cachedBankSyncSupport() -> SimpleFINServerSupport? {
        guard let serverURL = store.openedServerURLString, let fileID = store.openedCloudFileID else {
            return nil
        }
        return store.bankSyncSessionCache.simpleFINSupport(for: serverURL, fileID: fileID)
    }

    func cachedBankSyncRemoteAccounts() -> [SimpleFINRemoteAccount]? {
        guard let serverURL = store.openedServerURLString, let fileID = store.openedCloudFileID else {
            return nil
        }
        return store.bankSyncSessionCache.simpleFINRemoteAccounts(for: serverURL, fileID: fileID)
    }

    func bankSyncSupport(budgetID: String) async throws -> SimpleFINServerSupport {
        let database = try store.requireDatabase(for: budgetID)
        let generation = store.budgetSessionGeneration
        let context = try bankSyncContext(budgetID: budgetID)
        let support = try await context.transport.simpleFINStatus(fileID: context.fileID, token: context.token)
        try store.requireSyncSession(database: database, budgetID: budgetID, generation: generation)
        rememberBankSyncSupport(support)
        return support
    }

    // MARK: - Device-claim provider (plan Phase 5)

    /// One open budget's call identity for the server's SimpleFIN routes.
    struct SimpleFINServerContext {
        let transport: any SimpleFINServerTransport
        let fileID: String
        let token: String
    }

    /// Where downloads come from: the Actual server's SimpleFIN routes, or
    /// (fallback) the SimpleFIN bridge directly with a device-claimed key.
    enum BankSyncProvider {
        case server(SimpleFINServerContext)
        case device(SimpleFINBridgeClient)

        var isDevice: Bool {
            if case .device = self { return true }
            return false
        }

        func remoteAccounts() async throws -> [SimpleFINRemoteAccount] {
            switch self {
            case .server(let context):
                return try await context.transport.simpleFINAccounts(
                    fileID: context.fileID,
                    token: context.token
                ) ?? []
            case .device(let client):
                return try await client.remoteAccounts()
            }
        }

        func transactions(
            accountIDs: [String],
            startDates: [String]
        ) async throws -> SimpleFINTransactionsResponse {
            switch self {
            case .server(let context):
                guard let response = try await context.transport.simpleFINTransactions(
                    fileID: context.fileID,
                    token: context.token,
                    accountIDs: accountIDs,
                    startDates: startDates
                ) else { throw BankSyncStoreError.notConfigured }
                return response
            case .device(let client):
                return try await client.transactions(accountIDs: accountIDs, startDates: startDates)
            }
        }
    }

    /// `makeBankSyncProvider`: server `configured == true` wins; otherwise a
    /// device-claimed bridge key; otherwise a device-local configuration error. An unreachable server (a
    /// connection-level transport failure on the status probe) falls back to
    /// the device key when one exists and rethrows otherwise. The
    /// background path passes `deviceFallback: false` — the Phase 5 device
    /// key is never used there.
    func bankSyncProvider(
        budgetID: String,
        deviceFallback: Bool = true
    ) async throws -> BankSyncProvider {
        let database = try store.requireDatabase(for: budgetID)
        let generation = store.budgetSessionGeneration
        do {
            let context = try bankSyncContext(budgetID: budgetID)
            let support = try await context.transport.simpleFINStatus(fileID: context.fileID, token: context.token)
            try store.requireSyncSession(database: database, budgetID: budgetID, generation: generation)
            rememberBankSyncSupport(support)
            return try resolvedBankSyncProvider(
                support: support,
                context: context,
                deviceFallback: deviceFallback
            )
        } catch let error as ActualAPIError {
            try store.requireSyncSession(database: database, budgetID: budgetID, generation: generation)
            if deviceFallback, !error.isCancellation, case .transport = error,
               let device = try bankSyncDeviceClientIfPresent() {
                return .device(device)
            }
            throw error
        }
    }

    /// Uses a just-probed or cached status so `/simplefin/accounts` does not
    /// repeat the capability probe from the same open.
    private func resolvedBankSyncProvider(
        support: SimpleFINServerSupport,
        context: SimpleFINServerContext,
        deviceFallback: Bool
    ) throws -> BankSyncProvider {
        if support == .configured {
            return .server(context)
        }
        if !deviceFallback {
            throw BankSyncStoreError.serverCannotBankSync
        }
        if let device = try bankSyncDeviceClientIfPresent() {
            return .device(device)
        }
        throw BankSyncStoreError.notConfigured
    }

    /// Whether a device-claimed SimpleFIN access key is stored. Device-wide:
    /// not budget-scoped, survives budget switches, cleared only by erase
    /// (sign-out) or an explicit disconnect on the Bank Sync screen.
    func hasBankSyncDeviceKey() throws -> Bool {
        try store.keychain.readSimpleFINAccessURL() != nil
    }

    /// Claims a pasted setup token once and stores the access key in the
    /// Keychain. The key is never returned to callers or logged.
    func claimBankSyncDeviceToken(_ setupToken: String) async throws {
        let claimed = try await SimpleFINBridgeClient.claim(setupToken: setupToken)
        let base = claimed.baseURL.absoluteString
        let scheme = "https://"
        let hostAndPath = base.lowercased().hasPrefix(scheme) ? base.dropFirst(scheme.count) : base[...]
        let accessURL = "https://\(claimed.username):\(claimed.password)@\(hostAndPath)"
        try store.keychain.saveSimpleFINAccessURL(accessURL)
        store.bankSyncSessionCache.clearSimpleFINRemoteAccounts()
    }

    /// Disconnect forgets the device key only. Links and transactions stay.
    func forgetBankSyncDeviceKey() throws {
        try store.keychain.removeSimpleFINAccessURL()
        store.bankSyncSessionCache.clearSimpleFINRemoteAccounts()
    }

    private func bankSyncDeviceClientIfPresent() throws -> SimpleFINBridgeClient? {
        guard let stored = try store.keychain.readSimpleFINAccessURL() else { return nil }
        let credentials = try SimpleFINBridgeCredentials.accessCredentials(fromClaimBody: stored)
        let baseURL = try SimpleFINBridgeCredentials.baseURL(fromClaimBody: stored)
        return SimpleFINBridgeClient(
            baseURL: baseURL,
            username: credentials.username,
            password: credentials.password
        )
    }

    /// Remote SimpleFIN-side accounts through the resolved provider
    /// (server first, device-claimed bridge fallback).
    func bankSyncRemoteAccounts(budgetID: String) async throws -> [SimpleFINRemoteAccount] {
        let database = try store.requireDatabase(for: budgetID)
        let generation = store.budgetSessionGeneration
        let context = try bankSyncContext(budgetID: budgetID)
        let provider: BankSyncProvider
        if let cached = cachedBankSyncSupport() {
            provider = try resolvedBankSyncProvider(
                support: cached,
                context: context,
                deviceFallback: true
            )
        } else {
            provider = try await bankSyncProvider(budgetID: budgetID)
        }
        let accounts = try await provider.remoteAccounts()
        try store.requireSyncSession(database: database, budgetID: budgetID, generation: generation)
        rememberBankSyncRemoteAccounts(accounts)
        return accounts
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
        let database = try store.requireDatabase(for: budgetID)
        var builder = LocalFirstSyncMessageBuilder()
        let messages = try await BankSyncLinkSQL.makeBankSyncLinkMessages(
            accountID: localAccountID,
            remote: remote,
            builder: &builder,
            in: database
        )
        _ = try await database.commitLocalSyncMessagesAndEnqueue(messages)
        store.bankSyncGenerationByAccount[localAccountID] = nil
        try await store.finishCommittedAccountWrite(database: database, budgetID: budgetID)
    }

    /// loot-core `unlinkAccount`: clear a SimpleFIN link's columns and leave
    /// transactions. Other provider metadata is outside this mutation path.
    func unlinkBankAccount(_ localAccountID: String, budgetID: String) async throws {
        let database = try store.requireDatabase(for: budgetID)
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
        _ = try await database.commitLocalSyncMessagesAndEnqueue(messages)
        store.bankSyncGenerationByAccount[localAccountID] = nil
        try await store.finishCommittedAccountWrite(database: database, budgetID: budgetID)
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
        let database = try store.requireDatabase(for: budgetID)
        let sessionGeneration = store.budgetSessionGeneration
        guard store.bankSyncGenerationByAccount[plan.link.accountID] == plan.generation else {
            throw BankSyncStoreError.staleGeneration
        }
        guard plan.problems.isEmpty else {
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
              store.bankSyncGenerationByAccount[plan.link.accountID] == plan.generation else {
            throw BankSyncStoreError.staleGeneration
        }
        // Consume before awaiting the commit so overlapping runs cannot
        // both apply the same prepared inserts. A failed apply requires a new download.
        store.bankSyncGenerationByAccount[plan.link.accountID] = nil
        let pendingCommit = backgroundNotificationID.map {
            PendingNewTransactionCommit(
                transactionIDsByAccount: insertedIDsByAccount,
                source: .bankSync,
                notificationID: $0
            )
        }
        do {
            _ = try await BankSyncRunSQL.commitBankSyncMessages(
                messages,
                expectedLink: plan.link,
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
            )
        } catch LocalFirstError.importedTransactionConflict {
            // Another writer imported one of these rows after the plan was
            // reviewed. The generation is consumed, so a new download is required.
            throw BankSyncStoreError.staleGeneration
        }

        let result = BankSyncReview.ApplyResult(
            insertedCount: insertedCount,
            updatedCount: updatedCount,
            openingBalanceInserted: plan.openingBalance != nil,
            insertedTransactionIDsByAccount: insertedIDsByAccount
        )
        // A committed write cannot be reported as though it rolled back.
        var reloadError: Error?
        let refreshPending: Bool
        do {
            refreshPending = try await store.finishCommittedWrite(database: database, budgetID: budgetID) {
                do {
                    try store.requireSyncSession(database: database, budgetID: budgetID, generation: sessionGeneration)
                    try await store.reloadAfterTransactionMutation(
                        database: database,
                        budgetID: budgetID,
                        accountIDs: Array(affectedAccountIDs)
                    )
                } catch {
                    reloadError = error
                    throw error
                }
            }
        } catch {
            throw BankSyncCommittedRefreshError(result: result, underlyingError: error)
        }
        if refreshPending, let reloadError {
            throw BankSyncCommittedRefreshError(result: result, underlyingError: reloadError)
        }
        return result
    }

    // MARK: - Screen reads (Phase 4)

    /// Time kept back from a background run's limit for the work after the
    /// downloads: rules, matching and the commits.
    static let backgroundApplyReserve: Duration = .seconds(3)

    /// Background bank-sync step: download and auto-apply every open
    /// account linked to SimpleFIN or Enable Banking, through the SERVER
    /// connection only. Runs after a successful background `/sync/sync`; the
    /// toggle is consent to apply without a review sheet. Returns the
    /// inserted transaction IDs per local account so the workflow can feed
    /// the new-transaction notification pipeline (when the alerts toggle is
    /// also on).
    ///
    /// Enable Banking accounts are skipped for this wake when
    /// `/enablebanking/status` does not say configured. Their requests stop
    /// `backgroundApplyReserve` before `request.timeLimit`; accounts not
    /// reached are left for the next run with nothing stored.
    func backgroundBankSyncApply(
        request: BankSyncBackgroundApplyRequest
    ) async throws -> BankSyncBackgroundApplyResult {
        let budgetID = request.budgetID
        let database = try store.requireDatabase(for: budgetID)
        // Server connections only; the device key is never read here. The
        // planner's provider resolution enforces configured SimpleFIN
        // support once for the entire run.
        let openAccountIDs = try await AccountSQL.fetchAccounts(in: database)
            .filter { !$0.closed }
            .map(\.id)
        var linked = try await BankSyncLinkSQL.bankSyncLinkedAccounts(in: database)
            .filter {
                BankSyncProviderKind(syncSource: $0.syncSource) != nil
                    && openAccountIDs.contains($0.id)
            }
        let isEnableBanking = { (account: BankSyncLinkSQL.BankSyncLinkedAccount) in
            BankSyncProviderKind(syncSource: account.syncSource) == .enableBanking
        }
        if linked.contains(where: isEnableBanking) {
            let configured = try await enableBankingIsConfigured(budgetID: budgetID)
            if !configured {
                linked.removeAll(where: isEnableBanking)
                guard !linked.isEmpty else { throw BankSyncStoreError.serverCannotBankSync }
            }
        }
        if linked.isEmpty {
            // Nothing to sync; still say whether the server could.
            var configured = try await bankSyncSupport(budgetID: budgetID) == .configured
            if !configured {
                configured = try await enableBankingIsConfigured(budgetID: budgetID)
            }
            guard configured else {
                throw BankSyncStoreError.serverCannotBankSync
            }
            return BankSyncBackgroundApplyResult(
                accountCount: 0,
                insertedTransactionIDsByAccount: [:]
            )
        }

        var tally = BankSyncRunTally()
        var insertedTransactionIDsByAccount: [String: [String]] = [:]
        let run: BankSyncPlanWorkflows.DownloadRun
        do {
            run = try await store.bankSyncPlans.downloadBankSyncRun(
                accountIDs: linked.map(\.id),
                budgetID: budgetID,
                deviceFallback: false,
                enableBankingDeadline: request.timeLimit.map {
                    ContinuousClock.now.advanced(by: $0 - Self.backgroundApplyReserve)
                }
            )
            let plans = run.plans
            // Preflight every account before the first write. A malformed row in a
            // later account cannot leave earlier accounts applied from this wake.
            guard plans.allSatisfy(\.problems.isEmpty) else {
                throw BankSyncStoreError.unresolvedProblems
            }

            for plan in plans {
                try Task.checkCancellation()
                let result: BankSyncReview.ApplyResult
                do {
                    result = try await applyBankSyncPlan(
                        plan,
                        budgetID: budgetID,
                        backgroundNotificationID: request.notificationID
                    )
                } catch let error as BankSyncCommittedRefreshError {
                    tally.record(error.result, skipped: plan.durableStatus != .ok)
                    throw error
                }
                tally.record(result, skipped: plan.durableStatus != .ok)
                for (accountID, transactionIDs) in result.insertedTransactionIDsByAccount {
                    insertedTransactionIDsByAccount[accountID, default: []].append(contentsOf: transactionIDs)
                }
            }
        } catch {
            await recordBackgroundBankSyncRun(
                tally.stoppedSummary(totalCount: linked.count)
                    ?? (error.isCancellation ? nil : BankSyncRunTally.nothingSavedSummary),
                in: database
            )
            throw error
        }
        let outcome = tally.completedOutcome(plans: run.plans, simpleFINFailed: run.simpleFINFailure != nil)
        await recordBackgroundBankSyncRun(outcome.summary, failure: outcome.failure, in: database)
        // The Enable Banking accounts are saved; the step still reports the SimpleFIN failure.
        if let failure = run.simpleFINFailure { throw failure }
        return BankSyncBackgroundApplyResult(
            accountCount: linked.count,
            insertedTransactionIDsByAccount: insertedTransactionIDsByAccount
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
        in database: BudgetDatabase
    ) async {
        guard let summary else { return }
        try? await BankSyncRunSQL.saveBankSyncLastRun(BankSyncLastRun(
            finishedAt: Date(),
            trigger: .background,
            summary: summary,
            failure: failure
        ), in: database)
    }

    // MARK: - Last run

    func bankSyncLastRun(budgetID: String) async throws -> BankSyncLastRun? {
        try await BankSyncRunSQL.bankSyncLastRun(in: store.requireDatabase(for: budgetID))
    }

    func recordBankSyncLastRun(_ run: BankSyncLastRun, budgetID: String) async throws {
        try await BankSyncRunSQL.saveBankSyncLastRun(run, in: store.requireDatabase(for: budgetID))
    }

    /// Foreground/test convenience remains silent; only the background
    /// workflow supplies notification consent and a durable request identity.
    func backgroundBankSyncApply(budgetID: String) async throws -> BankSyncBackgroundApplyResult {
        try await backgroundBankSyncApply(request: .init(budgetID: budgetID, notificationID: nil))
    }

    /// One row of the Settings Bank Sync list: every open budget account
    /// with its link state. Derived once here so the view model never
    /// re-derives fallback expressions over raw reads.
    struct BankSyncAccountStatusRow: Identifiable, Equatable, Sendable {
        let id: String
        let name: String
        let isLinked: Bool
        let syncSource: String?
        let remoteAccountID: String?
        let lastSyncEpochMilliseconds: Int64?
        let durableStatus: String?
    }

    func bankSyncAccountRows(budgetID: String) async throws -> [BankSyncAccountStatusRow] {
        let database = try store.requireDatabase(for: budgetID)
        let accounts = try await AccountSQL.fetchAccounts(in: database).filter { !$0.closed }
        let linked = try await BankSyncLinkSQL.bankSyncLinkedAccounts(in: database)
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
        guard let urlString = store.openedServerURLString,
              let url = URL(string: urlString) else {
            throw LocalFirstError.missingServerURL
        }
        guard let fileID = store.openedCloudFileID else {
            throw LocalFirstError.missingBudgetFileID
        }
        let token = try store.keychain.readActualSyncToken()
        guard let token else {
            throw LocalFirstError.missingSyncToken
        }
        let endpoints = store.failoverEndpoints(for: urlString)
        if let primary = endpoints.primary, let fallback = endpoints.fallback,
           store.shouldSkipPrimary(primary: primary, fallback: fallback) {
            return BankSyncServerEndpoint(url: fallback, role: .fallback, fileID: fileID, token: token)
        }
        return BankSyncServerEndpoint(url: url, role: .primary, fileID: fileID, token: token)
    }

    private func bankSyncContext(budgetID: String) throws -> SimpleFINServerContext {
        let endpoint = try bankSyncServerEndpoint(budgetID: budgetID)
        return SimpleFINServerContext(
            transport: try store.transports.simpleFINTransport(for: endpoint.url, role: endpoint.role),
            fileID: endpoint.fileID,
            token: endpoint.token
        )
    }

    private func rememberBankSyncSupport(_ support: SimpleFINServerSupport) {
        guard let serverURL = store.openedServerURLString, let fileID = store.openedCloudFileID else {
            return
        }
        store.bankSyncSessionCache.rememberSimpleFINSupport(support, for: serverURL, fileID: fileID)
    }

    private func rememberBankSyncRemoteAccounts(_ accounts: [SimpleFINRemoteAccount]) {
        guard let serverURL = store.openedServerURLString, let fileID = store.openedCloudFileID else {
            return
        }
        store.bankSyncSessionCache.rememberSimpleFINRemoteAccounts(accounts, for: serverURL, fileID: fileID)
    }
}

/// The production conformer of the background workflow's bank-sync step seam.
extension BankSyncWorkflows: BackgroundBankSyncApplying {}
