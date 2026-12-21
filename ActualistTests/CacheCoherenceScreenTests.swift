import Foundation
import GRDB
import Testing
@testable import Actualist

/// A screen that copied a cache follows changes made elsewhere.
@MainActor
struct CacheCoherenceScreenTests {
    private typealias Bundle = LocalFirstActualStoreTests.OpenedWritableStoreBundle
    private static let budgetID = "group-1"

    enum Write: String, CaseIterable, Sendable, CustomTestStringConvertible {
        case assign = "an assignment"
        case carryoverForAll = "rollover for every category"
        case categoryNote = "a category note"
        case walletImport = "a Wallet import"
        case accountCreate = "a new account"
        case outboxFlushPull = "a remote change the outbox flush pulled"
        case flushBeforeAFailedPull = "a remote change a flush pulled before the pull failed"

        var testDescription: String { rawValue }
    }

    private static let fixtureSQL = """
        CREATE TABLE notes (id TEXT PRIMARY KEY, note TEXT);
        CREATE TABLE rules (id TEXT PRIMARY KEY, stage TEXT, conditions TEXT, actions TEXT, conditions_op TEXT, tombstone INTEGER);
        INSERT INTO rules VALUES (
            'rule', NULL,
            '[{"field":"description","op":"is","value":"coffee","type":"id"}]',
            '[{"field":"category","op":"set","value":"groceries","type":"id"}]', 'and', 0
        );
        ALTER TABLE transactions ADD COLUMN financial_id TEXT;
        ALTER TABLE transactions ADD COLUMN imported_description TEXT;
        ALTER TABLE transactions ADD COLUMN sort_order REAL;
        """

    private func makeBundle(extraSQL: String = "") async throws -> (Bundle, MerkleAwareSyncTransport) {
        let server = MerkleAwareSyncTransport()
        let bundle = try await LocalFirstActualStoreTests().makeOpenedWritableStoreBundle(
            syncTransportFactory: { _ in server }, additionalFixtureSQL: Self.fixtureSQL + extraSQL
        )
        try bundle.keychain.saveActualSyncToken("token")
        await bundle.store.syncClient.configure(LocalFirstSyncConfiguration(
            fileID: "file-1", groupID: Self.budgetID, nodeID: "node1", encryptionKeyID: nil, encryptionContext: nil
        ))
        return (bundle, server)
    }

    private func remote(
        _ dataset: String, _ row: String, _ column: String, _ value: String, counter: Int = 0
    ) -> ActualSyncDecodedMessage {
        ActualSyncDecodedMessage(
            timestamp: "2026-07-04T12:00:00.000Z-000\(counter)-00000000000000cc",
            dataset: dataset, row: row, column: column, serializedValue: value
        )
    }

    private func importFromWallet(_ store: LocalFirstActualStore) async throws {
        let candidate = WalletTransactionCandidate(
            financialID: "wallet-1", importedPayee: "WALLET CAFE", payeeName: "Wallet Cafe",
            date: try LocalFirstActualStoreTests().makeDate(year: 2026, month: 7, day: 18),
            amountMinorUnits: -840, isCleared: true
        )
        let result = try await store.walletImport.importWalletTransactions(
            [candidate], intoAccountID: "checking", budgetID: Self.budgetID
        )
        try #require(result.addedCount == 1)
    }

    @Test(arguments: Write.allCases)
    func aChangeMadeAnywhereSignalsTheScreensThatReadIt(_ write: Write) async throws {
        let (bundle, server) = try await makeBundle()
        let store = bundle.store
        let remoteOnly = write == .outboxFlushPull || write == .flushBeforeAFailedPull
        let caches: Set<BudgetCache> = remoteOnly ? [.accounts] : [.budgetMonth, .accounts]
        var before = store.cacheCoherence.revision(of: caches, budgetID: Self.budgetID)

        switch write {
        case .assign:
            _ = try await store.budget.assignCategoryBudgetAndRefresh(
                categoryID: "groceries", budgeted: 61_000, budgetID: Self.budgetID, month: "2026-07"
            ) {}
        case .carryoverForAll:
            _ = try await store.budget.setAllExpenseCategoryCarryoverAndRefresh(
                carryover: false, budgetID: Self.budgetID, startMonth: "2026-07"
            )
        case .categoryNote:
            let target = try #require(ActualNoteTarget.category(id: "groceries", title: "Groceries"))
            try await store.entityNotes.setEntityNoteAndRefresh(
                target: target, userBody: "Weekly shop", budgetID: Self.budgetID
            )
        case .walletImport:
            try await importFromWallet(store)
        case .accountCreate:
            try await store.accounts.createAccountAndRefresh(
                budgetID: Self.budgetID, name: "Vacation", offbudget: false
            )
        case .outboxFlushPull:
            // A sync sets the server the post-write flush uses.
            try await store.refresh(budgetID: Self.budgetID, serverURLString: "https://sync.example")
            try await server.seed([remote("accounts", "savings", "name", "S:Rainy Day")])
            try await store.payees.createPayeeAndRefresh(budgetID: Self.budgetID, name: "New Payee")
            before = store.cacheCoherence.revision(of: caches, budgetID: Self.budgetID)
            await store.syncLane?.scheduledFlushTask?.value
            let names = store.accounts.accountDisplays(budgetID: Self.budgetID).map(\.account.name)
            try #require(names.contains("Rainy Day"), "The flush must have pulled the remote change")
        case .flushBeforeAFailedPull:
            try await server.seed([remote("accounts", "savings", "name", "S:Rainy Day")])
            let database = try store.requireDatabase(for: Self.budgetID)
            _ = try await database.commitLocalSyncMessagesAndEnqueue([ActualSyncDecodedMessage(
                timestamp: "2026-07-05T12:00:00.000Z-0000-0123456789abcdef",
                dataset: "payees", row: "coffee", column: "name", serializedValue: "S:Local"
            )])
            // The flush's round pulls the rename; the pull after it fails.
            await server.setOnRequest { request in
                if request == 2 { throw URLError(.notConnectedToInternet) }
            }
            await #expect(throws: (any Error).self) {
                try await store.refresh(budgetID: Self.budgetID, serverURLString: "https://sync.example")
            }
            let names = store.accounts.accountDisplays(budgetID: Self.budgetID).map(\.account.name)
            #expect(names.contains("Rainy Day"))
        }

        let after = try #require(store.cacheCoherence.revision(of: caches, budgetID: Self.budgetID))
        #expect(after > (before ?? 0))
        // Another budget's screens never see it.
        #expect(store.cacheCoherence.revision(of: caches, budgetID: "other-budget") == nil)
    }

    @Test func aReactivatedGridReadsAChangeMadeWhileItWasHiddenOnce() async throws {
        let (bundle, _) = try await makeBundle()
        let store = bundle.store
        let anchor = try await store.budget.budgetMonth(budgetID: Self.budgetID, selectedMonth: "2026-07")
        let grid = BudgetViewportModel(repository: store.budget)
        let compact = BudgetViewModel(initialMonth: anchor, initialBudgetID: Self.budgetID)
        await grid.adoptCompactState(compact, budgetID: Self.budgetID, seed: anchor)
        func reactivate() async {
            await grid.activate(
                budgetID: Self.budgetID, monthCount: 2,
                changeRevision: store.cacheCoherence.revision(of: BudgetViewModel.followedCaches, budgetID: Self.budgetID)
            )
        }
        await reactivate()
        try #require(uncategorizedCount(grid.snapshot(for: "2026-07")) == nil)

        // Two changes while another sidebar item shows.
        try await importFromWallet(store)
        _ = try await store.budget.assignCategoryBudgetAndRefresh(
            categoryID: "groceries", budgeted: 61_000, budgetID: Self.budgetID, month: "2026-07"
        ) {}
        await reactivate()

        let stored = try await store.budget.budgetMonth(budgetID: Self.budgetID, selectedMonth: "2026-07")
        try #require(uncategorizedCount(stored) == 1)
        #expect(uncategorizedCount(grid.snapshot(for: "2026-07")) == 1)
        #expect(grid.snapshot(for: "2026-07")?.month == stored.month)
        // One read covered both changes, so activating again reads nothing.
        let shown = grid.snapshot(for: "2026-07")?.changeRevision
        await reactivate()
        #expect(grid.snapshot(for: "2026-07")?.changeRevision == shown)
    }

    @MainActor private final class ReadCount {
        var value = 0
    }

    @Test func anOpenRulesListFollowsARemoteChangeOnceAndNotItsOwnSave() async throws {
        let (bundle, server) = try await makeBundle()
        let appState = try LocalFirstActualStoreTests().makeAppState(for: bundle)
        let model = RulesListViewModel()
        await model.load(scope: .all, using: appState)
        try #require(model.rules.map(\.rawStage) == [nil])
        let reads = ReadCount()
        bundle.store.seams.rulesReadHook = { _ in reads.value += 1 }
        // As the Rules screens do on each change.
        func follow() async {
            await model.followChange(
                appState.dataRevision(of: RulesListViewModel.followedCaches), scope: .all, using: appState
            )
        }

        try await server.seed([remote("rules", "rule", "stage", "S:pre")])
        try #require(await appState.refreshLocalFirstData(budgetID: Self.budgetID))
        let afterSync = reads.value
        await follow()
        await follow()
        #expect(model.rules.map(\.rawStage) == ["pre"])
        #expect(reads.value == afterSync + 1)

        var draft = try #require(model.rules.first?.draft)
        draft.stage = .post
        #expect(await model.save(ruleID: "rule", draft: draft, using: appState))
        let afterSave = reads.value
        try #require(model.rules.map(\.rawStage) == ["post"])
        await follow()
        #expect(reads.value == afterSave)

        // The save commits, but only the list's follow-up read can show the new stage.
        bundle.store.seams.rulesReadHook = { _ in
            reads.value += 1
            if reads.value == afterSave + 1 { throw LocalFirstTestSyncError.failed }
        }
        draft.stage = .pre
        #expect(await model.save(ruleID: "rule", draft: draft, using: appState))
        #expect(model.rules.map(\.rawStage) == ["pre"])
        await follow()
        #expect(reads.value == afterSave + 2)
    }

    enum FailedWrite: String, CaseIterable, Sendable, CustomTestStringConvertible {
        case deletePayee = "deleting a payee"
        case saveRule = "saving a rule"
        case categorize = "categorizing a transaction"
        case confirmReconciled = "categorizing a reconciled transaction after its review"
        case assignInGrid = "assigning in the wide grid"

        var testDescription: String { rawValue }
    }

    /// A screen skips a change that lands while its own write runs, because
    /// the write reads the fresh value back. A write that fails reads nothing,
    /// so the screen reads the skipped change itself and keeps the error.
    @Test(arguments: FailedWrite.allCases)
    func aFailedWriteShowsTheChangeItSkippedAndKeepsItsError(_ write: FailedWrite) async throws {
        if write == .assignInGrid { return try await checkFailedGridAssignment() }
        let (bundle, server) = try await makeBundle(extraSQL: """
            ALTER TABLE transactions ADD COLUMN reconciled INTEGER;
            INSERT INTO transactions (id, acct, date, amount, category, tombstone, description, reconciled)
                VALUES ('loose', 'checking', 20260705, -500, NULL, 0, 'coffee', \(write == .confirmReconciled ? 1 : 0));
            """)
        let store = bundle.store
        let appState = try LocalFirstActualStoreTests().makeAppState(for: bundle)
        try await server.seed([
            remote("payees", "coffee", "name", "S:Renamed Cafe"),
            remote("rules", "rule", "stage", "S:pre", counter: 1)
        ])
        // The remote change lands while the write runs, and the open screen
        // is told about it.
        func landDuringWrite(_ follow: @escaping @MainActor @Sendable () async -> Void) {
            store.seams.userActionBeforeCommitHook = {
                store.seams.userActionBeforeCommitHook = nil
                _ = await appState.refreshLocalFirstData(budgetID: Self.budgetID)
                await follow()
            }
        }

        switch write {
        case .deletePayee:
            let model = PayeesViewModel()
            await model.load(using: appState)
            landDuringWrite {
                await model.followChange(appState.dataRevision(of: PayeesViewModel.followedCaches), using: appState)
            }
            #expect(await model.delete(payeeID: "missing", using: appState) == false)
            #expect(model.snapshot.payees.first { $0.id == "coffee" }?.name == "Renamed Cafe")
            #expect(model.errorMessage != nil)
        case .saveRule:
            let model = RulesListViewModel()
            await model.load(scope: .all, using: appState)
            let draft = try #require(model.rules.first?.draft)
            // A rule save has no pause to land a change in; one the list has
            // not followed yet when the save fails is the same.
            try #require(await appState.refreshLocalFirstData(budgetID: Self.budgetID))
            #expect(await model.save(ruleID: "missing", draft: draft, using: appState) == false)
            #expect(model.rules.map(\.rawStage) == ["pre"])
            #expect(model.errorMessage != nil)
        case .categorize, .confirmReconciled:
            let model = UncategorizedTransactionsViewModel(sessionGeneration: store.budgetSessionGeneration)
            await model.load(month: "2026-07", using: appState)
            let row = try #require(model.transactions.first { $0.id == "loose" })
            let missing = TransactionEditorCategoryOption(id: "missing", title: "Gone", amount: nil, valueText: nil)
            if write == .confirmReconciled {
                _ = await model.categorize(row, as: missing, month: "2026-07", using: appState)
            }
            landDuringWrite {
                await model.followChange(
                    appState.dataRevision(of: UncategorizedTransactionsViewModel.followedCaches),
                    month: "2026-07", using: appState
                )
            }
            let result: UncategorizedTransactionsViewModel.CategorizationResult
            if write == .categorize {
                result = await model.categorize(row, as: missing, month: "2026-07", using: appState)
            } else {
                let review = try #require(model.reconciledCategorization)
                let task = try #require(model.confirmReconciledCategorization(review, using: appState))
                result = await task.value
            }
            #expect(result == .failed)
            #expect(model.payeeNames["coffee"] == "Renamed Cafe")
            #expect(model.errorMessage != nil)
        case .assignInGrid:
            break
        }
    }

    private func checkFailedGridAssignment() async throws {
        func month(budgeted: Int, changeRevision: UInt64) -> LoadedBudgetMonth {
            var month = BudgetViewportFixtures.loaded("2026-07", budgeted: budgeted)
            month.changeRevision = changeRevision
            return month
        }
        let repository = BudgetViewportTestRepository()
        await repository.set(month(budgeted: 100, changeRevision: 1))
        let grid = BudgetViewportModel(repository: repository)
        await grid.load(budgetID: "budget", anchorMonth: "2026-07")
        grid.beginAssignmentEditing(categoryID: "groceries", month: "2026-07")
        grid.appendKeypadDigit(7)
        await repository.blockAssignment()
        await repository.setAssignmentError(LocalFirstError.refusedChange("Not saved."))
        let save = Task { await grid.submitAssignment() }
        await repository.waitUntilAssignmentBlocked()
        await repository.set(month(budgeted: 900, changeRevision: 2))
        await grid.followChange(2)
        #expect(grid.snapshot(for: "2026-07")?.month.totalBudgeted == 100)
        await repository.releaseAssignment()

        #expect(await save.value == false)
        #expect(grid.snapshot(for: "2026-07")?.month.totalBudgeted == 900)
        #expect(grid.assignmentWorkflow.errorMessage == "Not saved.")
        #expect(grid.assignmentWorkflow.draft?.inputDigits == "7")
        #expect(grid.selectedCell == .init(categoryID: "groceries", month: "2026-07"))
    }

    private func uncategorizedCount(_ month: LoadedBudgetMonth?) -> Int? {
        month?.alerts.first { $0.kind == "uncategorizedTransactions" }?.count
    }

}
