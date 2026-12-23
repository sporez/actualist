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

        /// An account the run reached and found nothing to report for.
        var hasNoChanges: Bool {
            addedCount == 0 && updatedCount == 0 && unchangedCount == 0 && problemCount == 0
                && matchLines.isEmpty && problemSummary == nil && statusText == nil
                && statusHintText == nil && openingBalanceText == nil
        }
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
    private(set) var accountLines: [BankSyncAccountLine] = []
    private(set) var remoteAccounts: [SimpleFINRemoteAccount] = []
    private(set) var remoteAccountsStatus: RemoteAccountsStatus = .idle
    private var results: [BankSyncResultSource] = []

    /// The result rows as shown: real names and amounts, or sample ones.
    var resultLines: [ResultLine] { results.map { $0.line(privacy) } }
    private(set) var selectedAccountID: String?
    /// Last finished run on this device, persisted per budget. Its summary
    /// includes completed work even when a later account fails.
    private(set) var lastRun: BankSyncLastRun?

    /// The last result's text; a saved account result names its account.
    var lastRunSummary: String? {
        guard let lastRun else { return nil }
        guard lastRun.trigger == .account, scopeAccountID == nil else { return lastRun.summary }
        return privacy.accountSummary(lastRun.summary, names: accountNames)
    }

    /// The failure shown under Sync All, naming the account it stopped on.
    var failureMessage: String? {
        guard case .failed(let message) = phase else { return nil }
        if message == lastRun?.summary { return lastRunSummary }
        return isPrivacyModeEnabled ? UserFacingErrorText.genericFailure : message
    }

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
        !isPrivacyModeEnabled && simpleFINAvailable && !isSyncing && sessionIsCurrent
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
    private func isDownloadable(_ line: BankSyncAccountLine) -> Bool {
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
    /// Sample Values: the screen's names and amounts are made up. The result
    /// rows and account lines keep the real ones, so switching it follows.
    private(set) var isPrivacyModeEnabled: Bool
    private let sessionGeneration: Int
    private let backgroundExecution: (any BackgroundExecutionAssertion)?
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
        isPrivacyModeEnabled: Bool = false,
        wallet: WalletImportCoordinator? = nil,
        backgroundExecution: (any BackgroundExecutionAssertion)? = nil
    ) {
        self.wallet = wallet
        self.backgroundExecution = backgroundExecution
        self.bankSync = bankSync
        self.runs = runs
        self.simpleFIN = simpleFIN
        self.enableBanking = enableBanking
        self.budgetID = budgetID
        self.currency = currency
        self.isDemoMode = isDemoMode
        self.isPrivacyModeEnabled = isPrivacyModeEnabled
        self.sessionGeneration = bankSync.sessionGeneration
        wallet?.updatePrivacyMode(isPrivacyModeEnabled)
    }

    func updatePrivacyMode(_ isEnabled: Bool) {
        isPrivacyModeEnabled = isEnabled
        wallet?.updatePrivacyMode(isEnabled)
    }

    private var privacy: BankSyncPrivacyProjection {
        BankSyncPrivacyProjection(isEnabled: isPrivacyModeEnabled, currency: currency)
    }

    func load() async {
        guard !isSyncing, sessionIsCurrent else { return }
        loadGeneration += 1
        let generation = loadGeneration
        await wallet?.refresh()
        guard canContinue(generation) else { return }
        // Do not start in `.loading` when a cached provider can enable Sync
        // All immediately.
        do {
            let rows = try await bankSync.bankSyncAccountRows(budgetID: budgetID)
            // The last-run record is display-only; an unreadable one must not
            // block Sync All.
            let persistedRun = try? await bankSync.bankSyncLastRun(budgetID: budgetID)
            guard isCurrent(generation) else { return }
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
                guard isCurrent(generation) else { return }
                try Task.checkCancellation()
                serverSupport = support
                applyCachedRemoteAccounts()
                phase = .ready
            } catch {
                guard isCurrent(generation) else { return }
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
            guard isCurrent(generation) else { return }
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
            guard isCurrent(generation) else { return }
            enableBankingSupport = support
            if support == .configured, isFailed {
                phase = .ready
            }
        } catch {
            guard isCurrent(generation) else { return }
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
        return await runManualSync()
    }

    func syncAll() async {
        guard scopeAccountID == nil, canSyncAll else { return }
        _ = await runManualSync()
    }

    // Cancellation stops new work, but a current run still owns its committed results.
    private func isCurrent(_ generation: Int) -> Bool {
        sessionIsCurrent && generation == loadGeneration
    }

    private func canContinue(_ generation: Int) -> Bool {
        isCurrent(generation) && !Task.isCancelled
    }

    /// Reserve the run before yielding. Only this user-initiated attempt gets
    /// extra time, including the provider check before a single-account pull.
    private func runManualSync() async -> String? {
        guard !Task.isCancelled else { return nil }
        loadGeneration += 1
        let generation = loadGeneration
        phase = .downloading
        lastRun = nil
        results = []
        let attempt = Task { [self] () -> String? in
            // Cancellation releases this run's reservation, never a newer run's.
            defer { if isCurrent(generation), isSyncing { phase = .ready } }
            guard canContinue(generation) else { return nil }
            if let id = scopeAccountID { return await performAccountSync(id, generation: generation) }
            await sync(remoteIDs: accountLines.filter(isDownloadable).map(\.id),
                       links: wallet?.syncableLinks ?? [], generation: generation)
            return nil
        }
        let handle = backgroundExecution?.begin(name: "Actualist manual bank sync") { attempt.cancel() }
        defer { handle?.end() }
        return await withTaskCancellationHandler {
            await attempt.value
        } onCancel: {
            attempt.cancel()
        }
    }

    private func performAccountSync(_ id: String, generation: Int) async -> String? {
        do {
            if let provider = accountLines.first(where: { $0.id == id })?.provider {
                // The planner resolves the same SimpleFIN server/device key route as Sync All.
                if provider == .enableBanking {
                    let support = try await enableBanking.support(budgetID: budgetID)
                    guard canContinue(generation) else { return nil }
                    guard support == .configured else {
                        let message = "Enable Banking is unavailable. Check your Actual server."
                        phase = .failed(message)
                        return message
                    }
                }
                await sync(remoteIDs: [id], links: [], generation: generation)
            } else if let link = wallet?.syncableLinks.first(where: { $0.accountID == id }) {
                await sync(remoteIDs: [], links: [link], generation: generation)
            } else {
                phase = .failed("This account is no longer linked.")
            }
        } catch {
            guard canContinue(generation) else { return nil }
            phase = error.userFacingMessage.map(Phase.failed) ?? .ready
        }
        guard canContinue(generation) else { return nil }
        return failureMessage ?? lastRun?.summary
    }

    private func sync(remoteIDs: [String], links: [WalletLink], generation: Int) async {
        // Inline-created Wallet destinations may be absent from the remote account snapshot.
        let names = Dictionary(uniqueKeysWithValues: (wallet?.rows ?? []).map { ($0.link.accountID, $0.name) })
        if !remoteIDs.isEmpty { await syncRemote(remoteIDs, generation: generation) }
        guard canContinue(generation), let wallet, !links.isEmpty else { return }
        let remotePhase = phase
        phase = .applying
        do {
            let result = try await wallet.run(links)
            guard isCurrent(generation) else { return }
            guard !result.outcomes.isEmpty else {
                phase = remotePhase
                return
            }
            let remoteSummary = lastRun?.summary
            let summary = result.summary(alongside: remoteSummary)
            await recordRun(summary, failure: lastRun?.failure, generation: generation)
            guard isCurrent(generation) else { return }
            results.append(contentsOf: result.outcomes.map { $0.resultSource(accountNames: names) })
            if result.count > 0, remoteSummary == BankSyncRunTally.nothingSavedSummary, let summary {
                phase = .failed(summary)
            } else if let error = result.failure {
                phase = .failed(error.sanitizedMessage(fallback: "Couldn’t sync Apple Wallet."))
            } else if case .failed = remotePhase {
                phase = remotePhase
            } else {
                phase = .ready
            }
        } catch {
            guard canContinue(generation) else { return }
            phase = error.userFacingMessage.map(Phase.failed) ?? .ready
        }
    }

    /// Validate the links together, then save each account independently.
    private func syncRemote(_ syncableAccountIDs: [String], generation: Int) async {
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
            guard canContinue(generation) else { return }
            guard plans.allSatisfy({ plan in
                accountLines.contains { line in
                    line.id == plan.link.accountID && line.remoteAccountID == plan.link.remoteAccountID
                        && line.provider == BankSyncProviderKind(syncSource: plan.link.syncSource)
                }
            }) else { throw BankSyncWorkflows.BankSyncStoreError.staleGeneration }
            guard !plans.isEmpty else {
                if let failure = run.simpleFINFailure { throw failure }
                phase = .failed("Nothing to sync.")
                return
            }
            guard plans.contains(where: \.problems.isEmpty) else {
                await bankSync.recordUnreadableDownloads(plans, budgetID: budgetID)
                guard canContinue(generation) else { return }
                results = plans.map { $0.resultSource(accountNames: accountNames, applied: false) }
                await recordRun(BankSyncRunTally.nothingSavedSummary, generation: generation)
                guard canContinue(generation) else { return }
                phase = .failed("Nothing was saved. Some bank transactions could not be read. See the details below.")
                await refreshAccountRowsAfterRun()
                return
            }
            phase = .applying
            // A failed SimpleFIN batch has one cause, shown in the last
            // result. Its accounts still commit their durable status but get
            // no result line; other providers' accounts keep theirs.
            let positions = Dictionary(uniqueKeysWithValues: plans.enumerated().map { ($1.link.accountID, $0) })
            defer { results.sort { positions[$0.id, default: 0] < positions[$1.id, default: 0] } }
            for initial in run.saveOrder(plans) {
                let plan = try await run.reconcile?(initial) ?? initial
                guard isCurrent(generation) else { return }
                try Task.checkCancellation()
                applyingAccountName = accountNames[plan.link.accountID] ?? "Account"
                let result: BankSyncReview.ApplyResult
                var refreshFailure: BankSyncCommittedRefreshError?
                do {
                    result = try await bankSync.applyBankSyncPlan(
                        plan, budgetID: budgetID, backgroundNotificationID: nil
                    )
                } catch BankSyncWorkflows.BankSyncStoreError.unresolvedProblems {
                    guard isCurrent(generation) else { return }
                    try Task.checkCancellation()
                    tally.recordSkipped()
                    results.append(plan.resultSource(accountNames: accountNames, applied: false))
                    continue
                } catch let error as BankSyncCommittedRefreshError {
                    result = error.result
                    refreshFailure = error
                }
                guard isCurrent(generation) else { return }
                tally.record(result, skipped: plan.durableStatus != .ok)
                if plan.wholeRequestFailure == nil {
                    results.append(plan.resultSource(accountNames: accountNames, applied: true))
                }
                if let refreshFailure { throw refreshFailure }
            }
            let outcome = tally.completedOutcome(plans: plans, simpleFINFailed: run.simpleFINFailure != nil)
            await recordRun(outcome.summary, failure: outcome.failure, generation: generation)
            guard canContinue(generation) else { return }
            if let failure = run.simpleFINFailure {
                // The Enable Banking accounts are saved; say why SimpleFIN's are not.
                phase = .failed(BankSyncRunTally.simpleFINNotSyncedNote
                    + (failure.userFacingMessage.map { " \($0)" } ?? ""))
            } else {
                phase = .ready
            }
        } catch {
            guard isCurrent(generation) else { return }
            await recordRun(
                tally.stoppedSummary(totalCount: syncableAccountIDs.count)
                    ?? (error.isCancellation ? nil : BankSyncRunTally.nothingSavedSummary),
                generation: generation
            )
            guard canContinue(generation) else { return }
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
        let generation = loadGeneration
        let outcome = phase
        phase = .applying
        defer {
            if isCurrent(generation) {
                phase = Task.isCancelled ? .ready : outcome
            }
        }
        do {
            let rows = try await bankSync.bankSyncAccountRows(budgetID: budgetID)
            guard canContinue(generation) else { return }
            accountLines = rows.map { $0.toLine(lastRunFailure: lastRun?.failure) }
        } catch {
            // The run outcome remains authoritative if the status read fails.
        }
    }

    /// Persists the run for later visits before publishing it. Call
    /// while the phase still rejects Sync All. The record is display-only, so
    /// a failed save keeps the run's own outcome.
    private func recordRun(_ summary: String?, failure: BankSyncWholeRequestFailure? = nil, generation: Int) async {
        guard let summary, isCurrent(generation) else { return }
        let run = BankSyncLastRun(
            finishedAt: Date(), trigger: scopeAccountID == nil ? .manual : .account, summary: summary, failure: failure
        )
        // The account alert already has context. Identify its account on a later Settings visit.
        let saved = accountLines.first { $0.id == scopeAccountID }?.scopedResult(run) ?? run
        try? await bankSync.recordBankSyncLastRun(saved, budgetID: budgetID)
        guard isCurrent(generation) else { return }
        lastRun = run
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

    var displayedAccounts: [BankSyncAccountLine] {
        BankSyncAccountLine.displayed(accounts: accountLines, wallet: wallet?.rows ?? []).map { line in
            var shown = line
            shown.name = privacy.accountName(line.name, id: line.walletRow?.link.accountID ?? line.id)
            return shown
        }
    }

    var selectedLine: BankSyncAccountLine? {
        displayedAccounts.first { $0.id == selectedAccountID }
    }

    /// SimpleFIN's user-facing account name for a linked remote identity.
    /// If fresh remote metadata is unavailable, retain friendly local copy;
    /// the opaque account id is deliberately never a display fallback.
    func linkedAccountDisplayName(for line: BankSyncAccountLine) -> String {
        if let row = line.walletRow { return wallet?.sourceDisplayName(row.link.source) ?? line.name }
        guard line.canUnlink,
              let remoteAccountID = line.remoteAccountID,
              let remote = remoteAccounts.first(where: { $0.accountID == remoteAccountID }) else {
            return line.name
        }
        let name = remote.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !name.isEmpty {
            return remoteAccountDisplayName(remote)
        }
        return institutionDisplayName(remote) ?? line.name
    }

    func institutionDisplayName(_ remote: SimpleFINRemoteAccount) -> String? {
        privacy.institution(remote)
    }

    /// A bank-side account's name in the link sheet.
    func remoteAccountDisplayName(_ remote: SimpleFINRemoteAccount) -> String {
        privacy.accountName(remote.name, id: remote.accountID)
    }

    /// Remote accounts not already linked to a local account.
    var linkableRemoteAccounts: [SimpleFINRemoteAccount] {
        let linkedRemoteIDs = Set(accountLines.map(\.remoteAccountID).compactMap { $0 })
        return remoteAccounts.filter { !linkedRemoteIDs.contains($0.accountID) }
    }

    func link(selectedRemote remote: SimpleFINRemoteAccount) async {
        guard !isPrivacyModeEnabled, let accountID = selectedAccountID, !isLinkWriteInFlight, wallet?.occupied(accountID) != true else {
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
        guard !isPrivacyModeEnabled, let line = selectedLine, !isLinkWriteInFlight else {
            return
        }
        if let row = line.walletRow, let wallet {
            await wallet.unlink(row.link)
            // An inline-created account may not be in the original bank snapshot.
            if !wallet.occupied(row.link.accountID) {
                selectedAccountID = nil
                await refreshAccountRowsAfterRun()
            }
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
