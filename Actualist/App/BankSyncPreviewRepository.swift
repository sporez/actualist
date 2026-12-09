#if DEBUG
import Foundation

/// A mixed-provider screenshot fixture. Reads the demo's account names; all
/// provider responses and writes are simulated in memory.
@MainActor
final class BankSyncPreviewRepository: BankSyncRepositoryProtocol, BankSyncRunRepositoryProtocol,
    SimpleFINRepositoryProtocol, EnableBankingRepositoryProtocol {
    private let accounts: any BankSyncRepositoryProtocol
    private let now = Date()
    private var lastRun: BankSyncLastRun?
    private let links = [
        (BankSyncLinkEligibility.simpleFINSource, ActualBankSyncDurableStatus.serverDown.rawValue),
        (BankSyncLinkEligibility.enableBankingSource, "pending"),
        (BankSyncLinkEligibility.enableBankingSource, ActualBankSyncDurableStatus.reauthRequired.rawValue),
    ]

    private init(accounts: any BankSyncRepositoryProtocol) {
        self.accounts = accounts
    }

    static func makeSession(appState: AppState, budgetID: String) -> BankSyncScreenSession {
        guard appState.isDemoMode else { return .live(appState: appState, budgetID: budgetID) }
        let store = appState.localFirstStore
        let fixture = BankSyncPreviewRepository(accounts: store.bankSync)
        let model = BankSyncViewModel(
            bankSync: fixture,
            runs: fixture,
            simpleFIN: fixture,
            enableBanking: fixture,
            budgetID: budgetID,
            currency: store.budgetCurrency(budgetID: budgetID)
        )
        return BankSyncScreenSession(model: model) {
            await model.load()
            await model.syncAll()
        }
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
        let day = BankSyncAmounts.todayDayID(now: now)
        let inserts: [BankSyncReconciliation.Candidate] = skipped ? [] : (0..<2).map { offset in
            BankSyncReconciliation.Candidate(
                financialID: "preview-\(index)-\(offset)", dayID: day, amountMinorUnits: -500,
                payeeName: "Coffee Shop", cleared: true
            )
        }
        let updates = index == 1 ? [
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
            insertedCount: plan.inserts.count, updatedCount: plan.updates.count, openingBalanceInserted: false,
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
