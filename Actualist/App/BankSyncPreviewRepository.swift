#if DEBUG
import Foundation
import Observation

/// A mixed-provider screenshot fixture. Reads the demo's account names; all
/// provider responses and writes are simulated in memory.
@MainActor
@Observable
final class BankSyncPreviewRepository: BankSyncRepositoryProtocol, BankSyncRunRepositoryProtocol,
    SimpleFINRepositoryProtocol, EnableBankingRepositoryProtocol, WalletImportRepositoryProtocol {
    private let accounts: any BankSyncRepositoryProtocol
    private let now = Date()
    private var lastRun: BankSyncLastRun?
    private let links: [(String, String)]
    private static let remoteLinks = [
        (BankSyncLinkEligibility.simpleFINSource, ActualBankSyncDurableStatus.serverDown.rawValue),
        (BankSyncLinkEligibility.enableBankingSource, "pending"),
        (BankSyncLinkEligibility.enableBankingSource, ActualBankSyncDurableStatus.reauthRequired.rawValue),
    ]

    private init(accounts: any BankSyncRepositoryProtocol, seedWallet: Bool) {
        self.accounts = accounts
        generation = accounts.sessionGeneration
        links = seedWallet ? Array(Self.remoteLinks.prefix(1)) : Self.remoteLinks
        if seedWallet {
            walletLinks = [
                WalletLink(source: sources[0], accountID: "savings", cutoff: now),
                WalletLink(source: sources[1], accountID: "credit", cutoff: now, result: WalletAccessError.denied.errorDescription)
            ]
        }
    }

    static func fixture(appState: AppState, budgetID: String) -> BankSyncPreviewRepository? {
        let store = appState.localFirstStore
        guard appState.isDemoMode, let opening = store.session, opening.isDemo, opening.budgetID == budgetID else {
            return nil
        }
        if let existing = opening.bankSyncPreview { return existing }
        let fixture = BankSyncPreviewRepository(
            accounts: store.bankSync, seedWallet: SimulatorLaunchCommand.fromProcessInfo()?.route == .tab(.accounts)
        )
        opening.bankSyncPreview = fixture
        return fixture
    }

    static func makeSession(appState: AppState, budgetID: String) -> BankSyncScreenSession {
        guard let fixture = fixture(appState: appState, budgetID: budgetID) else {
            return .live(appState: appState, budgetID: budgetID)
        }
        let store = appState.localFirstStore
        let model = BankSyncViewModel(
            bankSync: fixture,
            runs: fixture,
            simpleFIN: fixture,
            enableBanking: fixture,
            budgetID: budgetID,
            currency: store.budgetCurrency(budgetID: budgetID),
            isPrivacyModeEnabled: appState.settings.randomizedDisplayValuesEnabled,
            wallet: WalletImportCoordinator(
                repository: fixture, budgetID: budgetID, budgetName: "Demo Budget", suggestions: [:]
            )
        )
        return BankSyncScreenSession(model: model) {
            await model.load()
            // Each preview opening demonstrates changes. A manual repeat finds the same rows.
            fixture.lastRun = nil
            await model.syncAll()
        }
    }

    // Synthetic Wallet data lives only for the lifetime of this demo opening.
    private let sources = [
        WalletAccount(id: UUID(), name: "Apple Cash", currency: "USD"),
        WalletAccount(id: UUID(), name: "Apple Card", currency: "USD", isLiability: true)
    ]
    private var walletLinks: [WalletLink] = []
    var isAvailable: Bool { true }
    let generation: Int
    var server: String? { nil }

    func sharedAccounts(requestAccess: Bool) async throws -> [WalletAccount] { sources }

    func cachedLinks(budgetID: String) -> (links: [WalletLink], currency: BudgetCurrency, isAvailable: Bool)? {
        guard isCurrentSession(budgetID: budgetID, generation: generation) else { return nil }
        return (walletLinks, .usd, isAvailable)
    }

    func snapshot(budgetID: String) async throws -> WalletLinkSnapshot {
        let destinations = try await bankSyncAccountRows(budgetID: budgetID).map {
            ActualAccount(id: $0.id, name: $0.name, offbudget: false, closed: false, bankSyncLinked: $0.isLinked)
        }
        return WalletLinkSnapshot(links: walletLinks, destinations: destinations, currency: .usd)
    }

    func link(_ links: [WalletLink], budgetID: String, generation: Int) async throws {
        walletLinks.append(contentsOf: links)
    }

    func unlink(_ link: WalletLink, budgetID: String, generation: Int) async throws {
        walletLinks.removeAll { $0.id == link.id }
    }

    func sync(_ link: WalletLink, budgetID: String, notificationID: String?) async throws -> BankSyncReview.ApplyResult {
        guard let index = walletLinks.firstIndex(where: { $0.id == link.id }) else { throw WalletAccessError.accountChanged }
        walletLinks[index].lastSync = Date()
        walletLinks[index].result = "Everything already matches."
        return BankSyncReview.ApplyResult(
            insertedCount: 0, updatedCount: 0, openingBalanceMinorUnits: nil,
            insertedTransactionIDsByAccount: [:]
        )
    }

    var sessionGeneration: Int { accounts.sessionGeneration }

    func isCurrentSession(budgetID: String, generation: Int) -> Bool {
        accounts.isCurrentSession(budgetID: budgetID, generation: generation)
    }

    func bankSyncAccountRows(budgetID: String) async throws -> [BankSyncAccountStatusRow] {
        let rows = try await accounts.bankSyncAccountRows(budgetID: budgetID)
        let synced = Int64((now.timeIntervalSince1970 - 2 * 3_600) * 1_000)
        return rows.enumerated().map { index, account in
            guard links.indices.contains(index) else { return account }
            let (source, status) = links[index]
            return BankSyncAccountStatusRow(
                id: account.id, name: account.name, isLinked: true, syncSource: source,
                remoteAccountID: "preview-\(index)", lastSyncEpochMilliseconds: synced, durableStatus: status
            )
        }
    }

    func bankSyncLastRun(budgetID: String) async throws -> BankSyncLastRun? { lastRun }

    func recordBankSyncLastRun(_ run: BankSyncLastRun, budgetID: String) async throws {
        lastRun = run
    }

    func downloadBankSyncRun(
        accountIDs: [String],
        budgetID: String,
        omitsUnconfiguredSimpleFIN: Bool,
        beforeSimpleFINRequest: (@MainActor () async throws -> Void)?,
        enableBankingDeadline: ContinuousClock.Instant?
    ) async throws -> BankSyncDownloadRun {
        let rows = try await bankSyncAccountRows(budgetID: budgetID)
        let plans = rows.prefix(links.count).enumerated().compactMap { index, row in
            accountIDs.contains(row.id) ? samplePlan(for: row, index: index) : nil
        }
        return BankSyncDownloadRun(plans: plans)
    }

    private func samplePlan(for row: BankSyncAccountStatusRow, index: Int) -> BankSyncReview.AccountPlan {
        let skipped = index == 2
        let repeated = lastRun != nil
        let day = BankSyncAmounts.todayDayID(now: now)
        let inserts: [BankSyncReconciliation.Candidate] = skipped || repeated ? [] : (0..<2).map { offset in
            BankSyncReconciliation.Candidate(
                financialID: "preview-\(index)-\(offset)", dayID: day, amountMinorUnits: -500,
                payeeName: "Coffee Shop", cleared: true
            )
        }
        let updates = index == 1 && !repeated ? [
            BankSyncReconciliation.MatchedUpdate(
                existingID: "preview-match", financialID: "preview-matched-bank-id", payeeID: nil,
                categoryID: nil, importedPayee: nil, notes: nil, cleared: true, childIDs: []
            ),
        ] : []
        return BankSyncReview.AccountPlan(
            link: BankSyncLinkIdentity(
                storageID: "preview", accountID: row.id,
                remoteAccountID: "preview-\(index)", syncSource: links[index].0
            ),
            durableStatus: skipped ? .reauthRequired : .ok,
            inserts: inserts, updates: updates, matchDetails: [], unchangedCount: skipped ? 0 : 3,
            problems: [], openingBalance: nil, balanceDisposition: .preserve, generation: UUID()
        )
    }

    func applyBankSyncPlan(
        _ plan: BankSyncReview.AccountPlan,
        budgetID: String,
        backgroundNotificationID: String?
    ) async throws -> BankSyncReview.ApplyResult {
        BankSyncReview.ApplyResult(
            insertedCount: plan.inserts.count, updatedCount: plan.updates.count,
            openingBalanceMinorUnits: plan.openingBalance?.amountMinorUnits,
            insertedTransactionIDsByAccount: [:]
        )
    }

    func recordUnreadableDownloads(_ plans: [BankSyncReview.AccountPlan], budgetID: String) async {}

    func linkBankAccount(_ localAccountID: String, to remote: SimpleFINRemoteAccount, budgetID: String) async throws {
        throw LocalFirstError.unsupportedWrite
    }

    func unlinkBankAccount(_ localAccountID: String, budgetID: String) async throws {
        throw LocalFirstError.unsupportedWrite
    }

    func cachedSupport() -> BankSyncServerSupport? { .configured }
    func support(budgetID: String) async throws -> BankSyncServerSupport { .configured }
    func cachedRemoteAccounts() -> [SimpleFINRemoteAccount]? { [] }
    func remoteAccounts(budgetID: String) async throws -> [SimpleFINRemoteAccount] { [] }
    func usesDeviceKey(after error: any Error) -> Bool { false }
    func hasDeviceKey() throws -> Bool { false }
    func claimDeviceToken(_ setupToken: String) async throws { throw LocalFirstError.unsupportedWrite }
    func forgetDeviceKey() throws { throw LocalFirstError.unsupportedWrite }
}
#endif
