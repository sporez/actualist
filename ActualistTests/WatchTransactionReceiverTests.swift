import Foundation
import Testing
@testable import Actualist

@MainActor
struct WatchTransactionReceiverTests {
    private let fixtures = LocalFirstActualStoreTests()

    private func request(
        id: UUID = UUID(), budget: String = "group-1", file: String? = nil, amount: Int = 1_234, income: Bool = false,
        account: String? = "checking", payee: String? = nil, name: String? = nil, category: String? = "groceries"
    ) -> WatchTransactionRequest {
        WatchTransactionRequest(
            id: id, budgetID: budget, budgetFileID: file, direction: income ? .income : .expense, amountMinorUnits: amount,
            accountID: account, payeeID: payee, payeeName: name, categoryID: category,
            createdAt: Date(timeIntervalSince1970: 1_783_080_000), timeZoneIdentifier: "Pacific/Kiritimati"
        )
    }

    @Test(arguments: [false, true])
    func lateLockedDeliveryUsesTheEntryDayAndIsUndoable(income: Bool) async throws {
        let bundle = try await fixtures.makeOpenedWritableStoreBundle(additionalFixtureSQL: TrackingBudgetLifecycleTests.sql)
        let state = try fixtures.makeAppState(for: bundle)
        state.settings.shortcutsEnabled = false
        state.settings.shortcutsLockedLoggingEnabled = false
        state.settings.defaultAccountIDByBudgetID["group-1"] = "credit"
        bundle.store.reset()
        let session = ShortcutsBudgetSession(appState: state, isDeviceLocked: { true })
        await #expect(throws: ShortcutsError.shortcutsDisabled) { try await session.prepare() }
        let receiver = WatchTransactionReceiver(session: session)
        let entry = request(income: income, account: nil, category: income ? "salary" : "groceries")
        let expected = WatchTransactionResult.Outcome.saved(categoryName: income ? "Salary" : "Groceries")
        async let first = receiver.receive(entry)
        async let second = receiver.receive(entry)
        let results = await [first, second]
        #expect(results.map(\.outcome) == [expected, expected])
        #expect(await receiver.receive(entry).outcome == expected)
        let prepared = try await session.prepare(access: .watch)
        let row = try await prepared.actualTransaction(id: entry.id.uuidString)
        #expect(row.amount == (income ? 1_234 : -1_234))
        #expect(row.account == "credit")
        #expect(row.date == "2026-07-04")
        #expect(row.payee == nil)
        let history = try await bundle.store.history.recentBudgetActions(budgetID: "group-1")
        try #require(history.count == 1)
        #expect(history[0].source == .watch)
        let rows = HistoryRowPresentation.rows(
            from: history, categoryNames: [:], undoableActionID: history[0].id, currency: .usd, privacyEnabled: false
        )
        #expect(rows[0].detail.contains("Apple Watch"))
        try await bundle.store.history.undoBudgetActionAndRefresh(actionID: history[0].id, budgetID: "group-1")
        #expect(await receiver.receive(entry).outcome == .saved(categoryName: nil))
        #expect(try await bundle.store.transactions.sharedTransactionLookup(budgetID: "group-1", id: entry.id.uuidString) == .deleted)
    }

    @Test func existingRowsWinOverClosedAccountsAndNewRequestsAreValidated() async throws {
        let existing = UUID()
        let bundle = try await fixtures.makeOpenedWritableStoreBundle(additionalFixtureSQL: """
            UPDATE transactions SET id = '\(existing.uuidString)' WHERE id = 'txn';
            UPDATE accounts SET closed = 1 WHERE id = 'checking';
            UPDATE categories SET tombstone = 1 WHERE id = 'utilities';
            """)
        let state = try fixtures.makeAppState(for: bundle)
        let receiver = WatchTransactionReceiver(session: ShortcutsBudgetSession(appState: state))
        #expect(await receiver.receive(request(id: existing)).outcome == .saved(categoryName: "Groceries"))
        let invalid: [(WatchTransactionRequest, String)] = [
            (request(budget: "other", file: "file-2"), "Open this entry's budget on your iPhone, then try again."),
            (request(), ShortcutsError.accountClosed.localizedDescription),
            (request(account: "missing"), ShortcutsError.accountNotFound.localizedDescription),
            (request(account: "credit", category: "utilities"), "That category is no longer in this budget."),
            (request(account: "credit", category: "missing"), "That category is no longer in this budget."),
            (request(income: true, account: "credit"), "That category is no longer in this budget."),
            (request(amount: 0), ShortcutsError.amountInvalid.localizedDescription),
            (request(amount: WatchEntryDraft.maximumMinorUnits + 1), ShortcutsError.amountInvalid.localizedDescription)
        ]
        for (entry, reason) in invalid {
            #expect(await receiver.receive(entry).outcome == .refused(reason))
        }
        #expect(try await bundle.store.history.recentBudgetActions(budgetID: "group-1").isEmpty)
        // A sync reset gave this file a new budget ID while the entry waited.
        let afterReset = request(budget: "group-0", file: "file-1", account: "credit")
        #expect(await receiver.receive(afterReset).outcome == .saved(categoryName: "Groceries"))
    }

    @Test func deletedPayeeFallsBackToNameAndOffBudgetIgnoresCategory() async throws {
        let bundle = try await fixtures.makeOpenedWritableStoreBundle(
            additionalFixtureSQL: "UPDATE payees SET tombstone = 1 WHERE id = 'coffee';"
        )
        let state = try fixtures.makeAppState(for: bundle)
        let session = ShortcutsBudgetSession(appState: state)
        let receiver = WatchTransactionReceiver(session: session)
        let entry = request(account: "tracking", payee: "coffee", name: "Coffee Shop", category: "gone")
        #expect(await receiver.receive(entry).outcome == .saved(categoryName: nil))
        let row = try await session.actualTransaction(id: entry.id.uuidString)
        #expect(row.category == nil)
        #expect(row.payee != nil && row.payee != "coffee")
        #expect(try await session.transaction(id: entry.id.uuidString).payee == "Coffee Shop")
        state.settings.randomizedDisplayValuesEnabled = true
        let result = await receiver.receive(request())
        #expect(result.outcome == .saved(categoryName: PrivacyDisplay.sampleName(for: .category, id: "groceries")))
    }

    enum RemoteChange: CaseIterable, Sendable {
        case closeAccount, deleteAccount, deleteLegacyAccount, deleteCategory, deletePayee
    }

    // The transaction replay has no remote mutation between validation and commit.
    @Test(arguments: RemoteChange.allCases)
    func referencesChangeBeforeTheEntryCommits(_ change: RemoteChange) async throws {
        let bundle = try await fixtures.makeOpenedWritableStoreBundle(
            additionalFixtureSQL: change == .deleteLegacyAccount
                ? "ALTER TABLE accounts RENAME COLUMN tombstone TO deleted;" : ""
        )
        let state = try fixtures.makeAppState(for: bundle)
        state.settings.defaultAccountIDByBudgetID["group-1"] = "checking"
        let session = ShortcutsBudgetSession(appState: state)
        let entry = request(account: nil, payee: "coffee", name: "Coffee Shop")
        let database = try #require(bundle.store.database)
        let (dataset, row, column): (String, String, String) = switch change {
        case .closeAccount: ("accounts", "checking", "closed")
        case .deleteAccount: ("accounts", "checking", "tombstone")
        case .deleteLegacyAccount: ("accounts", "checking", "deleted")
        case .deleteCategory: ("categories", "groceries", "tombstone")
        case .deletePayee: ("payees", "coffee", "tombstone")
        }
        let remote = ActualSyncDecodedMessage(
            timestamp: "2026-07-04T12:00:00.000Z-0000-0000000000000002",
            dataset: dataset, row: row, column: column, serializedValue: "N:1"
        )
        bundle.store.seams.userActionBeforeCommitHook = { [store = bundle.store] in
            store.seams.userActionBeforeCommitHook = nil
            do {
                _ = try await database.applyRemoteSyncMessages([remote])
            } catch {
                Issue.record("Could not apply remote change: \(error)")
            }
        }
        let result = await WatchTransactionReceiver(session: session).receive(entry)
        let expected: WatchTransactionResult.Outcome = switch change {
        case .closeAccount: .refused(ShortcutsError.accountClosed.localizedDescription)
        case .deleteAccount, .deleteLegacyAccount: .refused(ShortcutsError.accountNotFound.localizedDescription)
        case .deleteCategory: .refused("That category is no longer in this budget.")
        case .deletePayee: .saved(categoryName: "Groceries")
        }
        #expect(result.outcome == expected)
        let history = try await bundle.store.history.recentBudgetActions(budgetID: "group-1")
        if change == .deletePayee {
            let saved = try await session.actualTransaction(id: entry.id.uuidString)
            #expect(saved.payee != nil && saved.payee != "coffee")
            #expect(try await session.transaction(id: entry.id.uuidString).payee == "Coffee Shop")
            #expect(history.count == 1)
        } else {
            #expect(history.isEmpty)
            #expect(try await database.pendingLocalSyncMessageCount() == 0)
            #expect(try await bundle.store.transactions.sharedTransactionLookup(
                budgetID: "group-1", id: entry.id.uuidString
            ) == .missing)
        }
    }

    @Test func aMergedPayeeUsesTheCurrentNameAndID() async throws {
        let bundle = try await fixtures.makeOpenedWritableStoreBundle(additionalFixtureSQL: """
            INSERT INTO payees VALUES ('bakery', 'The Bakery', NULL, 0);
            INSERT INTO payee_mapping VALUES ('bakery', 'bakery');
            """)
        let session = ShortcutsBudgetSession(appState: try fixtures.makeAppState(for: bundle))
        let entry = request(payee: "coffee", name: "Coffee Shop")
        try await bundle.store.payees.mergePayeesAndRefresh(
            budgetID: "group-1", sourcePayeeIDs: ["coffee"], targetPayeeID: "bakery"
        )
        let database = try #require(bundle.store.database)
        let before = try await PayeeSQL.fetchPayees(orderedForPicker: false, in: database)
        let result = await WatchTransactionReceiver(session: session).receive(entry)
        #expect(result.outcome == .saved(categoryName: "Groceries"))
        #expect(try await session.actualTransaction(id: entry.id.uuidString).payee == "bakery")
        #expect(try await session.transaction(id: entry.id.uuidString).payee == "The Bakery")
        #expect(try await PayeeSQL.fetchPayees(orderedForPicker: false, in: database) == before)
    }

    @Test func missingFileIsTemporaryWhileProtectedDataIsUnavailable() async throws {
        let bundle = try await fixtures.makeOpenedWritableStoreBundle()
        let state = try fixtures.makeAppState(for: bundle)
        bundle.store.reset()
        try bundle.fileManager.deleteImportedBudget(fileID: "file-1")
        let locked = ShortcutsBudgetSession(appState: state, isDeviceLocked: { true })
        let unlocked = ShortcutsBudgetSession(appState: state, isDeviceLocked: { false })
        let entry = request()
        let waiting = await WatchTransactionReceiver(session: locked).receive(entry)
        #expect(waiting.outcome == .postponed(ShortcutsError.deviceLocked.localizedDescription))
        await #expect(throws: ShortcutsError.budgetFileMissing) { try await locked.prepare() }
        let missing = await WatchTransactionReceiver(session: unlocked).receive(entry)
        #expect(missing.outcome == .refused(ShortcutsError.budgetFileMissing.localizedDescription))
    }

    @Test(arguments: [false, true])
    func queuedEntryCannotCrossASelectionChange(erase: Bool) async throws {
        let bundle = try await fixtures.makeOpenedWritableStoreBundle()
        let state = try fixtures.makeAppState(for: bundle)
        let session = ShortcutsBudgetSession(appState: state)
        let receiver = WatchTransactionReceiver(session: session)
        _ = try await bundle.store.budgetMonth(budgetID: "group-1", selectedMonth: "2026-07")
        let entry = request()
        let pending = try await session.withExclusiveWrite { _ in
            let task = Task { @MainActor in await receiver.receive(entry) }
            await runQueuedMainActorWork()
            #expect(session.queuedWriteCount == 1)
            if erase { await state.disconnectAndEraseLocalData() }
            else { state.settings.selectedBudgetID = "other" }
            return task
        }
        #expect(await pending.value.outcome == .postponed(ShortcutsError.budgetBusy.localizedDescription))
        if !erase {
            #expect(try await bundle.store.transactions.sharedTransactionLookup(
                budgetID: "group-1", id: entry.id.uuidString
            ) == .missing)
        }
    }
}
