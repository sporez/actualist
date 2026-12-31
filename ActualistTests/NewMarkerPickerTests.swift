import Foundation
import Testing
@testable import Actualist

/// Settings → Developer → Mark Transactions as New: any open budget in Actualist Dev, only the demo in a
/// Debug build of Actualist. "Real" budgets here are synthetic local ones that are not the demo.
@MainActor
struct NewMarkerPickerTests {
    private let fixtures = LocalFirstActualStoreTests()
    private static let fixtureSQL = """
        INSERT INTO transactions (id, acct, date, amount, category, description) VALUES
            ('dinner', 'savings', 20260702, -200, 'dining', 'coffee'), ('off', 'tracking', 20200101, -300, NULL, 'coffee');
        INSERT INTO transactions (id, acct, date, amount, category)
            WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < 2100)
            SELECT 'filler-' || i, 'checking', 20260601, -100, 'groceries' FROM n;
        """

    @MainActor
    private final class SystemLog {
        var badges: [Int] = []
        var permissionRequests = 0
    }

    @MainActor
    private final class Budget {
        let bundle: LocalFirstActualStoreTests.OpenedWritableStoreBundle
        let state: AppState
        private let system = SystemLog()
        var badges: [Int] { system.badges }
        var permissionRequests: Int { system.permissionRequests }

        init(_ fixtures: LocalFirstActualStoreTests) async throws {
            bundle = try await fixtures.makeOpenedWritableStoreBundle(additionalFixtureSQL: fixtureSQL)
            state = try fixtures.makeAppState(
                for: bundle,
                notificationAuthorizationRequester: { [system] in system.permissionRequests += 1; return true },
                applicationBadgeUpdater: { [system] in system.badges.append($0) }
            )
        }

        var pending: Set<String> { state.pendingNewTransactionIDs(budgetID: "group-1") }
        var stored: Set<String> {
            get async throws {
                let database = try #require(bundle.store.database)
                return Set(try await PendingNewTransactionSQL.pendingNewTransactionIDsByAccount(in: database).values.joined())
            }
        }

        func mark(
            _ ids: [String: [String]], generation: Int? = nil, installation: AppInstallationIdentity = .development
        ) async throws {
            try await state.markTransactionsAsNew(
                ids, budgetID: "group-1", generation: generation ?? bundle.store.budgetSessionGeneration,
                installation: installation
            )
        }
    }

    private func makeDemoState(badge: @escaping @MainActor (Int) -> Void) async throws -> AppState {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "ActualistNewMarkers-\(UUID().uuidString)", directoryHint: .isDirectory)
        let keychain = KeychainStore(
            service: "com.sporez.actualist.tests", account: UUID().uuidString, backend: FakeKeychainBackend()
        )
        let defaults = try #require(UserDefaults(suiteName: "ActualistTests.\(UUID().uuidString)"))
        let state = AppState(
            settingsStore: AppSettingsStore(defaults: defaults), keychain: keychain,
            localFirstStore: LocalFirstActualStore(
                keychain: keychain, fileManager: BudgetFileManager(applicationSupportURL: root)
            ),
            applicationBadgeUpdater: badge
        )
        await state.enterDemoMode()
        return state
    }

    @Test func markingChangesOnlyTheChosenMarkersAndTheBadge() async throws {
        let budget = try await Budget(fixtures)
        let store = budget.bundle.store
        let database = try #require(store.database)
        // A synced marker whose alert has not been delivered yet.
        try await store.pendingTransactions.registerRemotePendingNewTransactions(
            [.init(accountID: "savings", transactionIDs: ["dinner"])], budgetID: "group-1", notificationID: "sync-1"
        )
        let delivery = try await store.pendingTransactions.pendingNewTransactionDelivery(budgetID: "group-1")
        let unsent = try await database.pendingLocalSyncMessageCount()
        let rows = try await transactionRows(budget)

        try await budget.mark(["tracking": ["off"], "checking": ["txn"]])
        #expect(budget.pending == ["dinner", "off", "txn"])
        #expect(budget.badges == [3])
        try await budget.mark(["checking": ["txn"], "savings": ["dinner"]])
        #expect(budget.badges == [3, 3])

        // Seen, then new again: a sync could not do that, but testing has to.
        await budget.state.clearPendingNewTransactionIDs(.init(
            sessionGeneration: store.budgetSessionGeneration, budgetID: "group-1", accountID: nil,
            transactionIDs: ["off", "txn"]
        ))
        try await budget.mark(["tracking": ["off"]])
        #expect(budget.pending == ["dinner", "off"])
        #expect(try await budget.stored == ["dinner", "off"])
        #expect(budget.badges == [3, 3, 1, 2])
        #expect(budget.state.settingsStore.load().pendingNewTransactionIDsByAccount.count == 2)

        #expect(delivery?.transactionIDs == ["dinner"])
        #expect(try await store.pendingTransactions.pendingNewTransactionDelivery(budgetID: "group-1") == delivery)
        #expect(budget.permissionRequests == 0)
        #expect(budget.state.routeCoordinator.notificationReceipt == .finished)
        #expect(try await database.pendingLocalSyncMessageCount() == unsent)
        #expect(try await transactionRows(budget) == rows)
    }

    @Test func aDebugBuildOfActualistMarksOnlyTheDemo() async throws {
        let budget = try await Budget(fixtures)
        // A selection that claims to be the demo is not enough while another budget is open.
        for claimsDemo in [false, true] {
            if claimsDemo { budget.state.settings.selectedLocalFirstFileID = DemoBudget.fileID }
            #expect(!budget.state.canMarkTransactionsAsNew(installation: .production))
            await #expect(throws: NewMarkerError.budgetUnavailable) {
                try await budget.mark(["checking": ["txn"]], installation: .production)
            }
            await #expect(throws: NewMarkerError.budgetUnavailable) {
                try await budget.bundle.store.pendingTransactions.markChosenAsNew(
                    ["checking": ["txn"]], budgetID: "group-1",
                    generation: budget.bundle.store.budgetSessionGeneration, installation: .production
                )
            }
        }
        #expect(try await budget.stored.isEmpty && budget.badges.isEmpty)
        #expect(budget.state.canMarkTransactionsAsNew(installation: .development))

        var badges: [Int] = []
        let demo = try await makeDemoState { badges.append($0) }
        #expect(demo.canMarkTransactionsAsNew(installation: .production))
        try await demo.markTransactionsAsNew(
            ["checking": ["util-00145"], "invest": ["market-change-11"]], budgetID: DemoBudget.groupID,
            generation: demo.localFirstStore.budgetSessionGeneration, installation: .production
        )
        #expect(demo.pendingNewTransactionIDs(budgetID: DemoBudget.groupID) == ["util-00145", "market-change-11"])
        #expect(badges.last == 2)
    }

    enum Stale: CaseIterable {
        case movedAccount, deletedTransaction, unknownTransaction, deletedAccount, reopened, switched, closed
    }

    /// `txn` is still fine in each case. One stale choice is enough to mark nothing.
    @Test(arguments: Stale.allCases)
    func aStaleChoiceMarksNothing(_ stale: Stale) async throws {
        let budget = try await Budget(fixtures)
        let store = budget.bundle.store
        let generation = store.budgetSessionGeneration
        let database = try #require(store.database)
        func remote(_ dataset: String, _ row: String, _ column: String, _ value: LocalFirstSyncValue) async throws {
            _ = try await database.applyRemoteSyncMessages([ActualSyncDecodedMessage(
                timestamp: "2026-07-25T12:00:00.000Z-0001-remote", dataset: dataset, row: row, column: column,
                serializedValue: value.serialized
            )])
        }
        switch stale {
        case .movedAccount: try await remote("transactions", "off", "acct", .string("checking"))
        case .deletedTransaction: try await remote("transactions", "off", "tombstone", .int(1))
        case .deletedAccount: try await remote("accounts", "tracking", "tombstone", .int(1))
        case .unknownTransaction: break
        case .reopened: try await fixtures.reopenSameBudget(budget.bundle)
        case .switched:
            let other = try fixtures.installCachedBudget(in: budget.bundle, fileID: "file-2", groupID: "group-2")
            try #require(try await store.openCachedBudget(other))
            budget.state.settings.selectBudget(other)
        case .closed: store.closeOpenBudget()
        }

        await #expect(throws: NewMarkerError.self) {
            try await budget.mark(
                ["checking": ["txn"], "tracking": [stale == .unknownTransaction ? "missing" : "off"]], generation: generation
            )
        }

        #expect(budget.pending.isEmpty && budget.badges.isEmpty)
        if store.database != nil { #expect(try await budget.stored.isEmpty) }
    }

    @Test func theListOffersEveryAccountInPagesAndMarksTheChoice() async throws {
        let budget = try await Budget(fixtures)
        let state = budget.state
        let model = NewMarkerPickerModel(installation: .development)
        await model.load(state: state)
        #expect(model.phase == .ready)
        // Thousands of newer transactions elsewhere do not push the quiet off-budget account out.
        #expect(model.sections.map(\.id) == ["checking", "savings", "tracking"])
        #expect(model.sections.map(\.detail) == [nil, nil, "Off budget"])
        let checking = try #require(model.sections.first)
        #expect(checking.rows.count == 5 && !checking.reachedEnd && checking.rows.first?.id == "txn")
        await model.showMore(in: checking, state: state)
        #expect(model.sections.first?.rows.count == 30)
        #expect(Set(model.sections[0].rows.map(\.id)).count == 30)

        let off = try #require(model.sections.last?.rows.first)
        #expect(off.payee == "Coffee Shop" && model.sections.last?.reachedEnd == true)
        model.toggle(off)
        model.toggle(checking.rows[0])
        model.toggle(checking.rows[0])
        #expect(model.selectedIDs == ["off"])
        // Choosing is not marking.
        #expect(try await budget.stored.isEmpty)
        #expect(await model.mark(state: state) == 1)
        #expect(budget.pending == ["off"] && budget.badges == [1])

        state.updateRandomizedDisplayValuesEnabled(true)
        let again = NewMarkerPickerModel(installation: .development)
        await again.load(state: state)
        let marked = try #require(again.sections.last?.rows.first)
        #expect(marked.isNew)
        again.toggle(marked)
        #expect(again.selectedIDs.isEmpty)
        #expect(await again.mark(state: state) == nil)
        #expect(again.sections.last?.name != "Tracking" && marked.payee != off.payee && marked.amount != off.amount)
    }

    @Test func aListReadBeforeTheBudgetWasReopenedSaysNothingWasMarked() async throws {
        let budget = try await Budget(fixtures)
        let model = NewMarkerPickerModel(installation: .development)
        await model.load(state: budget.state)
        model.toggle(try #require(model.sections.last?.rows.first))
        try await fixtures.reopenSameBudget(budget.bundle)

        #expect(await model.mark(state: budget.state) == nil)

        #expect(model.errorMessage == NewMarkerError.budgetUnavailable.localizedDescription && !model.isMarking)
        #expect(try await budget.stored.isEmpty)
        let refused = NewMarkerPickerModel(installation: .production)
        await refused.load(state: budget.state)
        #expect(refused.phase == .failed(NewMarkerError.budgetUnavailable.localizedDescription))
        #expect(refused.sections.isEmpty)
    }

    private func transactionRows(_ budget: Budget) async throws -> [ActualTransaction] {
        try await budget.bundle.store.transactions.transactionPage(
            budgetID: "group-1", scope: .spending, query: .all, limit: 3_000, offset: 0
        ).transactions
    }
}
