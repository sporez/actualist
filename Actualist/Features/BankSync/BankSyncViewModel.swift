import Foundation
import Observation

/// Owns one-tap download/apply coordination and Bank Sync display state.
@MainActor
@Observable
final class BankSyncViewModel {
    enum Phase: Equatable {
        case idle
        case loading
        case ready
        case downloading
        case applying
        case failed(String)
    }

    /// Remote SimpleFIN accounts are for the link sheet only. Sync All must
    /// not wait on this list.
    enum RemoteAccountsStatus: Equatable {
        case idle
        case loading
        case ready
        case failed(String)
    }

    /// One account line on the screen, pre-formatted for display.
    struct AccountLine: Identifiable, Equatable {
        let id: String
        let name: String
        let isLinked: Bool
        /// The provider the link downloads through; nil when unlinked or
        /// linked to a provider Actualist cannot sync (GoCardless and others).
        let provider: BankSyncProviderKind?
        /// Provider-side account id when linked.
        let remoteAccountID: String?
        let lastSyncText: String
        let statusText: String?
        /// A line under the account, e.g. where to reconnect a failing link.
        let statusHintText: String?
        let statusColorKind: StatusColorKind
        /// The account sheet's footer for a linked account.
        let linkedFooterText: String

        /// Linked to a provider Actualist downloads from.
        var isSyncable: Bool { provider != nil }
        /// Only SimpleFIN links are made and removed here; Enable Banking
        /// links belong to the Actual web app.
        var canUnlink: Bool { provider == .simpleFIN }

        enum StatusColorKind {
            case none, healthy, pending, failed
        }
    }

    struct ReviewMatchLine: Identifiable, Equatable {
        let id: String
        let title: String
        let dateText: String
        let amountText: String
        let changes: [String]
    }

    /// Completed or blocked account outcome, never uncommitted proposed counts.
    struct ResultLine: Identifiable, Equatable {
        let id: String
        let accountName: String
        let addedCount: Int
        let updatedCount: Int
        let matchLines: [ReviewMatchLine]
        let unchangedCount: Int
        let problemCount: Int
        let problemSummary: String?
        let statusText: String?
        let statusHintText: String?
        let openingBalanceText: String?
    }

    private(set) var phase: Phase = .idle
    private(set) var serverSupport: BankSyncServerSupport?
    /// `/enablebanking/status`, asked only when an account is linked to
    /// Enable Banking.
    private(set) var enableBankingSupport: BankSyncServerSupport?
    /// A device-claimed SimpleFIN access key exists (Phase 5). Used as the
    /// provider only when the server cannot serve SimpleFIN itself.
    private(set) var hasDeviceKey = false
    private(set) var isClaiming = false
    /// Pasted setup token draft. Presentation-only; the store claims it and
    /// stores only the derived access key in the Keychain.
    var draftSetupToken = ""
    private(set) var accountLines: [AccountLine] = []
    private(set) var remoteAccounts: [SimpleFINRemoteAccount] = []
    private(set) var remoteAccountsStatus: RemoteAccountsStatus = .idle
    private(set) var resultLines: [ResultLine] = []
    private(set) var selectedAccountID: String?
    /// Last finished run on this device, persisted per budget. Its summary
    /// includes completed work even when a later account fails.
    private(set) var lastRun: BankSyncLastRun?

    var lastRunCaption: String? {
        lastRun.map { BankSyncCopy.lastRunCaption($0, now: Date()) }
    }

    var isSyncing: Bool { phase == .downloading || phase == .applying }

    var canSyncAll: Bool {
        (hasWallet || accountLines.contains(where: isDownloadable))
            && (phase == .ready || isFailed)
            && sessionIsCurrent
            && !isDemoMode
            && !isClaiming
    }

    private var isFailed: Bool {
        if case .failed = phase { return true }
        return false
    }

    var canLinkAccounts: Bool {
        simpleFINAvailable && !isSyncing && sessionIsCurrent
    }

    /// Background bank sync downloads from the server's providers, or from
    /// SimpleFIN with the key saved on this device.
    var canEnableBackgroundSync: Bool {
        hasWallet || simpleFINAvailable || enableBankingSupport == .configured
    }

    var hasWallet: Bool { wallet?.syncableLinks.isEmpty == false }

    var providerText: String {
        let other = BankSyncCopy.providerText(
            support: serverSupport, hasDeviceKey: hasDeviceKey,
            enableBanking: enableBankingSupport, isDemoMode: isDemoMode
        )
        guard hasWallet else { return other }
        return simpleFINAvailable || enableBankingSupport == .configured ? "Apple Wallet · " + other : "Apple Wallet"
    }

    var connectionFooter: String? {
        if hasWallet && !simpleFINAvailable && enableBankingSupport != .configured {
            return "Apple Wallet syncs on this device. You can also connect other banks with SimpleFIN."
        }
        return BankSyncCopy.connectionFooter(
            support: serverSupport, hasDeviceKey: hasDeviceKey, enableBanking: enableBankingSupport, isDemoMode: isDemoMode
        )
    }

    /// A SimpleFIN setup token can be entered whenever the server does not
    /// serve SimpleFIN, also beside Enable Banking.
    var showsSimpleFINTokenSection: Bool {
        serverSupport != .configured
    }

    var canClaimDeviceToken: Bool {
        !isClaiming
            && !isSyncing
            && sessionIsCurrent
            && !draftSetupToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// SimpleFIN downloads through the server, or the device key when the
    /// server has none.
    private var simpleFINAvailable: Bool {
        serverSupport == .configured || hasDeviceKey
    }

    /// Whether Sync All downloads this account now.
    private func isDownloadable(_ line: AccountLine) -> Bool {
        switch line.provider {
        case .simpleFIN: simpleFINAvailable
        case .enableBanking: enableBankingSupport == .configured
        case nil: false
        }
    }

    var syncButtonTitle: String {
        switch phase {
        case .downloading: "Downloading…"
        case .applying: "Applying…"
        default: "Sync All"
        }
    }

    let wallet: WalletImportCoordinator?
    private let bankSync: any BankSyncRepositoryProtocol
    private let runs: any BankSyncRunRepositoryProtocol
    private let simpleFIN: any SimpleFINRepositoryProtocol
    private let enableBanking: any EnableBankingRepositoryProtocol
    private let budgetID: String
    private let currency: BudgetCurrency
    let isDemoMode: Bool
    private let sessionGeneration: Int
    private var scopeAccountID: String?
    private var loadGeneration = 0
    /// Identifies the latest remote-accounts request so a superseded one only
    /// resets `.loading` when no newer request owns it.
    private var remoteAccountsRequest = 0
    /// A link or unlink write (and its refresh) is running; a second tap must
    /// not issue another write.
    private var isLinkWriteInFlight = false

    private var sessionIsCurrent: Bool {
        bankSync.isCurrentSession(budgetID: budgetID, generation: sessionGeneration)
    }

    init(
        bankSync: any BankSyncRepositoryProtocol,
        runs: any BankSyncRunRepositoryProtocol,
        simpleFIN: any SimpleFINRepositoryProtocol,
        enableBanking: any EnableBankingRepositoryProtocol,
        budgetID: String,
        currency: BudgetCurrency,
        isDemoMode: Bool = false,
        wallet: WalletImportCoordinator? = nil
    ) {
        self.wallet = wallet
        self.bankSync = bankSync
        self.runs = runs
        self.simpleFIN = simpleFIN
        self.enableBanking = enableBanking
        self.budgetID = budgetID
        self.currency = currency
        self.isDemoMode = isDemoMode
        self.sessionGeneration = bankSync.sessionGeneration
    }

    func load() async {
        guard !isSyncing, sessionIsCurrent else { return }
        await wallet?.refresh()
        guard sessionIsCurrent else { return }
        loadGeneration += 1
        let generation = loadGeneration
        // Do not start in `.loading` when a cached provider can enable Sync
        // All immediately.
        do {
            let rows = try await bankSync.bankSyncAccountRows(budgetID: budgetID)
            // The last-run record is display-only; an unreadable one must not
            // block Sync All.
            let persistedRun = try? await bankSync.bankSyncLastRun(budgetID: budgetID)
            guard sessionIsCurrent, generation == loadGeneration else { return }
            try Task.checkCancellation()
            accountLines = rows.map { $0.toLine(lastRunFailure: persistedRun?.failure) }
            lastRun = persistedRun
            if isDemoMode {
                serverSupport = nil
                enableBankingSupport = nil
                hasDeviceKey = false
                remoteAccounts = []
                remoteAccountsStatus = .idle
                phase = .ready
                return
            }
            // Read the device key before probing the server: a claimed token
            // must surface even when the probe fails.
            do {
                hasDeviceKey = try simpleFIN.hasDeviceKey()
            } catch {
                hasDeviceKey = false
                throw error
            }
            applyCachedSession()
            if phase != .ready {
                phase = hasWallet ? .ready : .loading
            }
            do {
                let support = try await simpleFIN.support(budgetID: budgetID)
                guard sessionIsCurrent, generation == loadGeneration else { return }
                try Task.checkCancellation()
                serverSupport = support
                applyCachedRemoteAccounts()
                phase = .ready
            } catch {
                guard sessionIsCurrent, generation == loadGeneration else { return }
                if hasDeviceKey, simpleFIN.usesDeviceKey(after: error) {
                    serverSupport = nil
                    applyCachedRemoteAccounts()
                    phase = .ready
                } else if hasWallet || simpleFIN.cachedSupport() != nil {
                    phase = .ready
                } else {
                    phase = error.userFacingMessage.map(Phase.failed) ?? .ready
                }
            }
            await loadEnableBankingSupport(generation: generation)
        } catch {
            guard sessionIsCurrent, generation == loadGeneration else { return }
            phase = error.userFacingMessage.map(Phase.failed) ?? .ready
        }
    }

    /// Loads SimpleFIN-side accounts for the link sheet. Safe to call while
    /// Sync All is already enabled; cancellation leaves a loading state idle.
    func ensureRemoteAccounts() async {
        guard canLinkAccounts, !isDemoMode else {
            return
        }
        switch remoteAccountsStatus {
        case .ready, .loading:
            return
        case .idle, .failed:
            break
        }
        if applyCachedRemoteAccounts() {
            return
        }
        remoteAccountsStatus = .loading
        remoteAccountsRequest += 1
        let request = remoteAccountsRequest
        let generation = loadGeneration
        // Superseded results are dropped. If this request still owns a
        // `.loading` status, return it to idle so a later call can retry.
        func isCurrent() -> Bool {
            guard sessionIsCurrent else { return false }
            if generation != loadGeneration {
                if request == remoteAccountsRequest, case .loading = remoteAccountsStatus {
                    remoteAccountsStatus = .idle
                }
                return false
            }
            return true
        }
        do {
            let accounts = try await simpleFIN.remoteAccounts(budgetID: budgetID)
            guard isCurrent() else { return }
            try Task.checkCancellation()
            remoteAccounts = accounts
            remoteAccountsStatus = .ready
        } catch where error.isCancellation {
            guard isCurrent() else { return }
            if case .loading = remoteAccountsStatus {
                remoteAccountsStatus = .idle
            }
        } catch {
            guard isCurrent() else { return }
            remoteAccountsStatus = error.userFacingMessage.map(RemoteAccountsStatus.failed) ?? .idle
        }
    }

    private var usesEnableBanking: Bool {
        accountLines.contains { $0.provider == .enableBanking }
    }

    private func applyCachedSession() {
        if let cached = simpleFIN.cachedSupport() {
            serverSupport = cached
            phase = .ready
        }
        enableBankingSupport = usesEnableBanking ? enableBanking.cachedSupport() : nil
        _ = applyCachedRemoteAccounts()
    }

    /// A failed probe keeps a cached answer. A configured answer also clears
    /// a SimpleFIN probe failure: the server is reachable and Sync All can
    /// run for the Enable Banking accounts.
    private func loadEnableBankingSupport(generation: Int) async {
        guard usesEnableBanking else {
            enableBankingSupport = nil
            return
        }
        do {
            let support = try await enableBanking.support(budgetID: budgetID)
            guard sessionIsCurrent, generation == loadGeneration else { return }
            enableBankingSupport = support
            if support == .configured, isFailed {
                phase = .ready
            }
        } catch {
            guard sessionIsCurrent, generation == loadGeneration else { return }
            enableBankingSupport = enableBanking.cachedSupport()
        }
    }

    @discardableResult
    private func applyCachedRemoteAccounts() -> Bool {
        if let remotes = simpleFIN.cachedRemoteAccounts() {
            remoteAccounts = remotes
            remoteAccountsStatus = .ready
            return true
        }
        remoteAccounts = []
        remoteAccountsStatus = .idle
        return false
    }

    /// The account menu reads local eligibility only. Capability probes and
    /// provider credentials belong to the explicit sync action.
    func prepareAccount(_ id: String) async -> Bool {
        guard !isDemoMode, sessionIsCurrent, !isSyncing else { return false }
        scopeAccountID = id
        await wallet?.refresh()
        guard sessionIsCurrent, !Task.isCancelled,
              let rows = try? await bankSync.bankSyncAccountRows(budgetID: budgetID),
              let row = rows.first(where: { $0.id == id }),
              sessionIsCurrent, !Task.isCancelled else { return false }
        accountLines = [row.toLine(lastRunFailure: nil)]
        phase = .ready
        return accountLines.first?.isSyncable == true || wallet?.syncableLinks.contains { $0.accountID == id } == true
    }

    func syncAccount(_ id: String) async -> String? {
        guard scopeAccountID == id, phase == .ready || isFailed, sessionIsCurrent, !isDemoMode else { return nil }
        phase = .downloading
        do {
            if let provider = accountLines.first(where: { $0.id == id })?.provider {
                // The planner resolves the same SimpleFIN server/device key route as Sync All.
                if provider == .enableBanking, try await enableBanking.support(budgetID: budgetID) != .configured {
                    phase = .failed("Enable Banking is unavailable. Check your Actual server.")
                } else {
                    await sync(remoteIDs: [id], links: [])
                }
            } else if let link = wallet?.syncableLinks.first(where: { $0.accountID == id }) {
                await sync(remoteIDs: [], links: [link])
            } else {
                phase = .failed("This account is no longer linked.")
            }
        } catch {
            phase = error.userFacingMessage.map(Phase.failed) ?? .ready
        }
        guard sessionIsCurrent, !Task.isCancelled else { return nil }
        if case .failed(let message) = phase { return message }
        return lastRun?.summary
    }

    func syncAll() async {
        guard scopeAccountID == nil, canSyncAll else { return }
        await sync(remoteIDs: accountLines.filter(isDownloadable).map(\.id), links: wallet?.syncableLinks ?? [])
    }

    private func sync(remoteIDs: [String], links: [WalletLink]) async {
        guard sessionIsCurrent, !Task.isCancelled else { return }
        loadGeneration += 1
        phase = .downloading
        lastRun = nil
        resultLines = []
        if !remoteIDs.isEmpty { await syncRemote(remoteIDs) }
        guard sessionIsCurrent, !Task.isCancelled, let wallet, !links.isEmpty else { return }
        let remotePhase = phase
        phase = .applying
        do {
            let result = try await wallet.run(links)
            guard sessionIsCurrent else { return }
            await recordRun(result.summary(alongside: lastRun?.summary), failure: lastRun?.failure)
            if let error = result.failure {
                phase = .failed(error.sanitizedMessage(fallback: "Couldn’t sync Apple Wallet."))
            } else if case .failed = remotePhase {
                phase = remotePhase
            } else {
                phase = .ready
            }
        } catch {
            phase = error.userFacingMessage.map(Phase.failed) ?? .ready
        }
    }

    /// Preflight every remote plan before applying the first account.
    private func syncRemote(_ syncableAccountIDs: [String]) async {
        var tally = BankSyncRunTally()
        var applyingAccountName: String?
        do {
            let run = try await runs.downloadBankSyncRun(
                accountIDs: syncableAccountIDs,
                budgetID: budgetID,
                omitsUnconfiguredSimpleFIN: false,
                beforeSimpleFINRequest: nil,
                enableBankingDeadline: nil
            )
            let selected = Set(syncableAccountIDs)
            let plans = run.plans.filter { selected.contains($0.link.accountID) }
            guard sessionIsCurrent else { return }
            guard plans.allSatisfy({ plan in
                accountLines.contains { line in
                    line.id == plan.link.accountID && line.remoteAccountID == plan.link.remoteAccountID
                        && line.provider == BankSyncProviderKind(syncSource: plan.link.syncSource)
                }
            }) else { throw BankSyncWorkflows.BankSyncStoreError.staleGeneration }
            try Task.checkCancellation()
            guard !plans.isEmpty else {
                if let failure = run.simpleFINFailure { throw failure }
                phase = .failed("Nothing to sync.")
                return
            }
            guard plans.allSatisfy(\.problems.isEmpty) else {
                await bankSync.recordUnreadableDownloads(plans, budgetID: budgetID)
                guard sessionIsCurrent else { return }
                resultLines = plans.map {
                    $0.toLine(accountNames: accountNames, currency: currency, applied: false)
                }
                await recordRun(BankSyncRunTally.nothingSavedSummary)
                phase = .failed("Nothing was saved. Some bank transactions could not be read. See the details below.")
                await refreshAccountRowsAfterRun()
                return
            }
            phase = .applying
            // A failed SimpleFIN batch has one cause, shown in the last
            // result. Its accounts still commit their durable status but get
            // no result line; other providers' accounts keep theirs.
            for plan in plans {
                guard sessionIsCurrent else { return }
                try Task.checkCancellation()
                applyingAccountName = accountNames[plan.link.accountID] ?? "Account"
                let result: BankSyncReview.ApplyResult
                var refreshFailure: BankSyncCommittedRefreshError?
                do {
                    result = try await bankSync.applyBankSyncPlan(
                        plan, budgetID: budgetID, backgroundNotificationID: nil
                    )
                } catch let error as BankSyncCommittedRefreshError {
                    result = error.result
                    refreshFailure = error
                }
                guard sessionIsCurrent else { return }
                tally.record(result, skipped: plan.durableStatus != .ok)
                if plan.wholeRequestFailure == nil {
                    resultLines.append(plan.toLine(accountNames: accountNames, currency: currency, applied: true))
                }
                if let refreshFailure { throw refreshFailure }
            }
            let outcome = tally.completedOutcome(plans: plans, simpleFINFailed: run.simpleFINFailure != nil)
            await recordRun(outcome.summary, failure: outcome.failure)
            if let failure = run.simpleFINFailure {
                // The Enable Banking accounts are saved; say why SimpleFIN's are not.
                phase = .failed(BankSyncRunTally.simpleFINNotSyncedNote
                    + (failure.userFacingMessage.map { " \($0)" } ?? ""))
            } else {
                phase = .ready
            }
        } catch {
            guard sessionIsCurrent else { return }
            await recordRun(
                tally.stoppedSummary(totalCount: syncableAccountIDs.count)
                    ?? (error.isCancellation ? nil : BankSyncRunTally.nothingSavedSummary)
            )
            phase = error.userFacingMessage.map { message in
                .failed((applyingAccountName.map { "\($0): " } ?? "") + message)
            } ?? .ready
        }
        await refreshAccountRowsAfterRun()
    }

    /// Refreshes account status without a new capability request or reopening
    /// the run. Keeps an active phase until the read finishes to reject repeated
    /// taps, then restores the run's outcome.
    private func refreshAccountRowsAfterRun() async {
        let outcome = phase
        phase = .applying
        do {
            let rows = try await bankSync.bankSyncAccountRows(budgetID: budgetID)
            guard sessionIsCurrent else { return }
            accountLines = rows.map { $0.toLine(lastRunFailure: lastRun?.failure) }
        } catch {
            // The run outcome remains authoritative if the status read fails.
        }
        guard sessionIsCurrent else { return }
        phase = outcome
    }

    /// Publishes the run immediately and persists it for later visits. Call
    /// while the phase still rejects Sync All. The record is display-only, so
    /// a failed save keeps the run's own outcome.
    private func recordRun(_ summary: String?, failure: BankSyncWholeRequestFailure? = nil) async {
        guard let summary, sessionIsCurrent else { return }
        let run = BankSyncLastRun(
            finishedAt: Date(), trigger: scopeAccountID == nil ? .manual : .account, summary: summary, failure: failure
        )
        lastRun = run
        try? await bankSync.recordBankSyncLastRun(run, budgetID: budgetID)
    }

    // MARK: - Device token (Phase 5)

    /// Claims the pasted setup token once and stores the derived access key
    /// in the Keychain. The token draft is cleared either way on success.
    func claimDeviceToken() async {
        guard canClaimDeviceToken else {
            return
        }
        isClaiming = true
        defer { isClaiming = false }
        do {
            try await simpleFIN.claimDeviceToken(draftSetupToken)
            draftSetupToken = ""
            await load()
        } catch {
            phase = error.userFacingMessage.map(Phase.failed) ?? .ready
        }
    }

    /// Disconnect forgets the device key only. Links and transactions stay.
    func forgetDeviceKey() async {
        guard !isSyncing, sessionIsCurrent else { return }
        do {
            try simpleFIN.forgetDeviceKey()
            hasDeviceKey = try simpleFIN.hasDeviceKey()
            await load()
        } catch {
            phase = error.userFacingMessage.map(Phase.failed) ?? .ready
        }
    }

    // MARK: - Link / unlink sheet

    func selectAccount(_ id: String) {
        guard !isSyncing else { return }
        selectedAccountID = id
    }

    func dismissAccountSheet() {
        selectedAccountID = nil
    }

    var selectedLine: AccountLine? {
        accountLines.first { $0.id == selectedAccountID }
    }

    /// SimpleFIN's user-facing account name for a linked remote identity.
    /// If fresh remote metadata is unavailable, retain friendly local copy;
    /// the opaque account id is deliberately never a display fallback.
    func linkedAccountDisplayName(for line: AccountLine) -> String {
        guard line.canUnlink,
              let remoteAccountID = line.remoteAccountID,
              let remote = remoteAccounts.first(where: { $0.accountID == remoteAccountID }) else {
            return line.name
        }
        let name = remote.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !name.isEmpty {
            return name
        }
        if let institution = (remote.institution ?? remote.orgName)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !institution.isEmpty {
            return institution
        }
        return line.name
    }

    /// Remote accounts not already linked to a local account.
    var linkableRemoteAccounts: [SimpleFINRemoteAccount] {
        let linkedRemoteIDs = Set(accountLines.map(\.remoteAccountID).compactMap { $0 })
        return remoteAccounts.filter { !linkedRemoteIDs.contains($0.accountID) }
    }

    func link(selectedRemote remote: SimpleFINRemoteAccount) async {
        guard let accountID = selectedAccountID, !isLinkWriteInFlight, wallet?.occupied(accountID) != true else {
            return
        }
        isLinkWriteInFlight = true
        defer { isLinkWriteInFlight = false }
        do {
            try await bankSync.linkBankAccount(accountID, to: remote, budgetID: budgetID)
            selectedAccountID = nil
            await load()
        } catch {
            phase = error.userFacingMessage.map(Phase.failed) ?? .ready
        }
    }

    func unlinkSelected() async {
        guard let line = selectedLine, !isLinkWriteInFlight else {
            return
        }
        guard line.canUnlink else {
            phase = .failed(
                BankSyncWorkflows.BankSyncStoreError.notSimpleFINLinked.localizedDescription
            )
            return
        }
        let accountID = line.id
        isLinkWriteInFlight = true
        defer { isLinkWriteInFlight = false }
        do {
            try await bankSync.unlinkBankAccount(accountID, budgetID: budgetID)
            selectedAccountID = nil
            await load()
        } catch {
            phase = error.userFacingMessage.map(Phase.failed) ?? .ready
        }
    }

    private var accountNames: [String: String] {
        Dictionary(uniqueKeysWithValues: accountLines.map { ($0.id, $0.name) })
    }
}

private extension BankSyncAccountStatusRow {
    func toLine(lastRunFailure: BankSyncWholeRequestFailure?) -> BankSyncViewModel.AccountLine {
        let provider = isLinked ? BankSyncProviderKind(syncSource: syncSource) : nil
        return BankSyncViewModel.AccountLine(
            id: id,
            name: name,
            isLinked: isLinked,
            provider: provider,
            remoteAccountID: remoteAccountID,
            lastSyncText: BankSyncCopy.lastSyncText(
                epochMilliseconds: lastSyncEpochMilliseconds,
                isLinked: isLinked
            ),
            statusText: BankSyncCopy.statusText(
                durableStatus: durableStatus,
                lastRunFailure: lastRunFailure,
                provider: provider
            ),
            statusHintText: BankSyncCopy.failedHint(durableStatus: durableStatus, provider: provider),
            statusColorKind: BankSyncCopy.statusColorKind(
                durableStatus: durableStatus,
                isLinked: isLinked
            ),
            linkedFooterText: BankSyncCopy.linkedFooter(provider: provider, durableStatus: durableStatus)
        )
    }
}

private extension BankSyncReview.AccountPlan {
    func toLine(
        accountNames: [String: String],
        currency: BudgetCurrency,
        applied: Bool
    ) -> BankSyncViewModel.ResultLine {
        BankSyncViewModel.ResultLine(
            id: link.accountID,
            accountName: accountNames[link.accountID] ?? "Account",
            addedCount: applied ? inserts.count + (openingBalance != nil ? 1 : 0) : 0,
            updatedCount: applied ? updates.count : 0,
            matchLines: (applied ? matchDetails : []).map { detail in
                BankSyncViewModel.ReviewMatchLine(
                    id: detail.transactionID,
                    title: detail.currentPayeeName ?? "Transaction",
                    dateText: BankSyncCopy.dayText(detail.dayID),
                    amountText: currency.formatted(detail.amountMinorUnits),
                    changes: detail.changes.map(BankSyncCopy.matchChangeText)
                )
            },
            unchangedCount: applied ? unchangedCount : 0,
            problemCount: problems.count,
            problemSummary: BankSyncCopy.problemSummary(problems),
            statusText: durableStatus == .ok
                ? (applied ? nil : "Not saved")
                : "Skipped · \(BankSyncCopy.statusText(durableStatus: durableStatus.rawValue, provider: BankSyncProviderKind(syncSource: link.syncSource)) ?? "Failed")",
            statusHintText: BankSyncCopy.failedHint(
                durableStatus: durableStatus.rawValue,
                provider: BankSyncProviderKind(syncSource: link.syncSource)
            ),
            openingBalanceText: (applied ? openingBalance : nil).map {
                currency.formatted($0.amountMinorUnits)
            }
        )
    }
}
