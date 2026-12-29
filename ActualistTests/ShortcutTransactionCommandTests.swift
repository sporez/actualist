import Foundation
import Testing
@testable import Actualist

@MainActor
struct ShortcutTransactionCommandTests {
    private let fixtures = LocalFirstActualStoreTests()

    private func makeSession(
        defaultAccountID: String? = nil,
        extraSQL: String = ""
    ) async throws -> (session: ShortcutsBudgetSession, appState: AppState) {
        let bundle = try await fixtures.makeOpenedWritableStoreBundle(additionalFixtureSQL: extraSQL)
        let appState = try fixtures.makeAppState(for: bundle)
        if let defaultAccountID {
            appState.settings.defaultAccountIDByBudgetID["group-1"] = defaultAccountID
        }
        return (ShortcutsBudgetSession(appState: appState), appState)
    }

    private func makeSplitSession() async throws -> ShortcutsBudgetSession {
        let (session, _) = try await makeSession(
            extraSQL: """
            INSERT INTO transactions (id, acct, date, amount, category, tombstone, parent_id, is_parent)
                VALUES ('split-parent', 'checking', 20260710, -5000, NULL, 0, NULL, 1);
            INSERT INTO transactions (id, acct, date, amount, category, tombstone, parent_id, is_parent, isChild)
                VALUES ('split-a', 'checking', 20260710, -2000, 'groceries', 0, 'split-parent', 0, 1);
            INSERT INTO transactions (id, acct, date, amount, category, tombstone, parent_id, is_parent, isChild)
                VALUES ('split-b', 'checking', 20260710, -3000, 'utilities', 0, 'split-parent', 0, 1);
            """
        )
        return session
    }

    @Test func logSpendUsesNegativeAmountAndPayeeName() async throws {
        let (session, appState) = try await makeSession()
        let before = appState.dataRevision(of: [.transactionFeeds]) ?? 0
        let transaction = try await ShortcutTransactionCommand.log(
            .init(
                amountMinorUnits: 1_250,
                direction: .spend,
                accountID: "checking",
                payeeName: "Cafe",
                categoryID: "groceries",
                cleared: false
            ),
            session: session
        )
        #expect(transaction.payee == "Cafe")
        #expect(transaction.amount?.amount == Decimal(string: "-12.50"))
        #expect(transaction.category == "Groceries")
        #expect(!transaction.cleared)
        // Open screens follow the write.
        #expect((appState.dataRevision(of: [.transactionFeeds]) ?? 0) > before)
    }

    @Test func logInflowUsesPositiveAmount() async throws {
        let (session, _) = try await makeSession()
        let transaction = try await ShortcutTransactionCommand.log(
            .init(
                amountMinorUnits: 20_000,
                direction: .inflow,
                accountID: "checking",
                payeeName: "Paycheck",
                cleared: false
            ),
            session: session
        )
        #expect(transaction.amount?.amount == Decimal(200))
    }

    nonisolated private static let groupedAccounts = """
        INSERT INTO messages_crdt (timestamp, dataset, row, column, value) VALUES
            ('2026-07-01T12:00:00.000Z-0000-remote', 'account_groups', 'cash', 'name', 'S:Cash'),
            ('2026-07-01T12:00:01.000Z-0000-remote', 'accounts', 'checking', 'account_group_id', 'S:cash'),
            ('2026-07-01T12:00:02.000Z-0000-remote', 'accounts', 'savings', 'account_group_id', 'S:cash');
        """

    // Missing id makes the group query fail while accounts and transaction writes still work.
    nonisolated private static let unreadableGroups = "CREATE TABLE account_groups (name TEXT);"

    @Test(arguments: [
        ("checking", "", false, "checking"),
        ("tracking", "", false, "tracking"),
        (nil, "", false, "savings"),
        ("checking", "UPDATE accounts SET closed = 1 WHERE id = 'checking'", false, "savings"),
        ("deleted", "", false, "savings"),
        (nil, "UPDATE accounts SET closed = 1 WHERE id = 'savings'", false, "credit"),
        (nil, "UPDATE accounts SET sort_order = 0 WHERE id = 'tracking'", true, "checking"),
        (nil, groupedAccounts, true, "credit"),
        (nil, groupedAccounts, false, "credit"),
        ("savings", unreadableGroups, true, "savings"),
        (nil, unreadableGroups, true, nil),
        (nil, "UPDATE accounts SET closed = 1 WHERE offbudget = 0", false, "tracking"),
        (nil, "UPDATE accounts SET closed = 1", false, nil)
    ])
    func logWithoutAccount(
        defaultID: String?, fixtureSQL: String, cold: Bool, expectedID: String?
    ) async throws {
        let bundle = try await fixtures.makeOpenedWritableStoreBundle(additionalFixtureSQL: fixtureSQL)
        let store = bundle.store
        if cold { store.reset() }
        let state = try fixtures.makeAppState(for: bundle)
        state.setDefaultAccountID(defaultID, budgetID: "group-1")
        let session = ShortcutsBudgetSession(appState: state)
        if cold {
            try await session.prepare()
            try #require(store.accounts.cachedAccountDisplays == nil)
        } else {
            state.updateAccountOrder(["tracking", "savings", "credit"], budgetID: "group-1")
            try await store.accounts.refreshAccountsWithBalances(budgetID: "group-1")
            if fixtureSQL == Self.groupedAccounts {
                store.accounts.invalidateCaches([.accountGroups], in: try #require(store.session))
            }
        }

        let input = ShortcutTransactionCommand.LogInput(amountMinorUnits: 500, direction: .spend, payeeName: "Snack")
        var expectedRows = Set<String>()
        if let expectedID {
            let saved = try await ShortcutTransactionCommand.log(input, session: session)
            #expect(try await session.actualTransaction(id: saved.id).account == expectedID)
            expectedRows.insert(saved.id)
        } else {
            let error: ShortcutsError = fixtureSQL == Self.unreadableGroups ? .writeFailed : .defaultAccountMissing
            await #expect(throws: error) {
                try await ShortcutTransactionCommand.log(input, session: session)
            }
        }
        let messages = try fixtures.storedCRDTMessages(at: bundle.fileManager.databaseURL(fileID: "file-1"))
        #expect(Set(messages.filter { $0.dataset == "transactions" }.map(\.row)) == expectedRows)
    }

    @Test func transferMovesBetweenAccounts() async throws {
        let (session, _) = try await makeSession()
        let transaction = try await ShortcutTransactionCommand.transfer(
            fromAccountID: "checking",
            toAccountID: "savings",
            amountMinorUnits: 5_000,
            date: nil,
            notes: nil,
            session: session
        )
        #expect(transaction.isTransfer)
        #expect(transaction.account == "Checking")
        #expect(transaction.amount?.amount == Decimal(string: "-50"))
    }

    @Test func omittedCategoryStillLogs() async throws {
        let (session, _) = try await makeSession()
        let transaction = try await ShortcutTransactionCommand.log(
            .init(
                amountMinorUnits: 800,
                direction: .spend,
                accountID: "checking",
                payeeName: "Mystery",
                cleared: false
            ),
            session: session
        )
        #expect(transaction.category == nil)
    }

    @Test(arguments: ["Coffee Shop", "Bakery"])
    func updatingOnlyThePayeeNameReplacesThePayee(name: String) async throws {
        let (session, _) = try await makeSession()
        let created = try await ShortcutTransactionCommand.log(
            .init(amountMinorUnits: 900, direction: .spend, accountID: "checking", payeeName: "Shop", cleared: false),
            session: session
        )

        let updated = try await ShortcutTransactionCommand.update(
            .init(transactionID: created.id, payeeName: name),
            session: session
        )

        #expect(updated.payee == name)
        let storedPayeeID = try await session.actualTransaction(id: created.id).payee
        let payees = try await session.payees(includeTransfers: false)
        #expect(payees.first { $0.id == storedPayeeID }?.name == name)
        #expect(payees.count { $0.name == name } == 1)
    }

    @Test(arguments: ["coffee", "coffee-2"])
    func updatingWithTheCurrentPayeeNameKeepsThatPayeeAmongDuplicates(payeeID: String) async throws {
        let (session, _) = try await makeSession(extraSQL: """
            INSERT INTO payees VALUES ('coffee-2', 'Coffee Shop', NULL, 0);
            INSERT INTO payee_mapping VALUES ('coffee-2', 'coffee-2');
            """)
        let created = try await ShortcutTransactionCommand.log(
            .init(amountMinorUnits: 900, direction: .spend, accountID: "checking", payeeID: payeeID, cleared: false),
            session: session
        )

        _ = try await ShortcutTransactionCommand.update(
            .init(transactionID: created.id, payeeName: "coffee shop"),
            session: session
        )

        #expect(try await session.actualTransaction(id: created.id).payee == payeeID)
    }

    @Test func updateAndCategorizeAndDeleteApplyImmediately() async throws {
        let (session, _) = try await makeSession()
        let created = try await ShortcutTransactionCommand.log(
            .init(
                amountMinorUnits: 900,
                direction: .spend,
                accountID: "checking",
                payeeName: "Shop",
                cleared: false
            ),
            session: session
        )

        let updated = try await ShortcutTransactionCommand.update(
            .init(transactionID: created.id, notes: "Updated note"),
            session: session
        )
        #expect(updated.notes == "Updated note")

        let categorized = try await ShortcutTransactionCommand.categorize(
            transactionID: created.id,
            categoryID: "groceries",
            session: session
        )
        #expect(categorized.category == "Groceries")

        let cleared = try await ShortcutTransactionCommand.setCleared(
            transactionID: created.id,
            cleared: true,
            session: session
        )
        #expect(cleared.cleared)

        let deleted = try await ShortcutTransactionCommand.delete(
            transactionID: created.id,
            session: session
        )
        #expect(deleted.payee == "Shop")
        await #expect(throws: ShortcutsError.transactionNotFound) {
            _ = try await session.transaction(id: created.id)
        }
    }

    @Test func uniqueMatchAllowsPrefixAndRejectsAmbiguity() throws {
        struct Named { let name: String }
        let items = [Named(name: "Checking"), Named(name: "Savings"), Named(name: "Check Card")]
        let savings = try ShortcutTransactionCommand.uniqueMatch(
            in: items,
            named: \.name,
            query: "sav",
            notFound: .accountNotFound
        )
        #expect(savings.name == "Savings")
        #expect(throws: ShortcutsError.ambiguousMatch) {
            _ = try ShortcutTransactionCommand.uniqueMatch(
                in: items,
                named: \.name,
                query: "check",
                notFound: .accountNotFound
            )
        }
    }

    @Test func omittedCategoryAppliesMatchingPayeeRule() async throws {
        let bundle = try await fixtures.makeOpenedWritableStoreBundle(
            additionalFixtureSQL: """
            CREATE TABLE rules (
                id TEXT PRIMARY KEY,
                conditions TEXT,
                actions TEXT,
                tombstone INTEGER
            );
            INSERT INTO rules VALUES (
                'cafe-rule',
                '[{"field":"payee_name","op":"is","value":"Rule Cafe"}]',
                '[{"field":"category","op":"set","value":"groceries"}]',
                0
            );
            """
        )
        let appState = try fixtures.makeAppState(for: bundle)
        let session = ShortcutsBudgetSession(appState: appState)
        let transaction = try await ShortcutTransactionCommand.log(
            .init(
                amountMinorUnits: 800,
                direction: .spend,
                accountID: "checking",
                payeeName: "Rule Cafe",
                cleared: false
            ),
            session: session
        )
        #expect(transaction.category == "Groceries")
    }

    @Test func logRejectsClosedAccounts() async throws {
        let (session, _) = try await makeSession(
            extraSQL: "INSERT INTO accounts VALUES ('closed', 'Old Card', 0, 1, 0, 9);"
        )
        await #expect(throws: ShortcutsError.accountClosed) {
            _ = try await ShortcutTransactionCommand.log(
                .init(
                    amountMinorUnits: 500,
                    direction: .spend,
                    accountID: "closed",
                    payeeName: "Nope",
                    cleared: false
                ),
                session: session
            )
        }
    }

    @Test func transactionLookupFindsRowsOutsideTheRecentPage() async throws {
        var inserts = ["INSERT INTO transactions (id, acct, date, amount, category, tombstone, parent_id, is_parent) VALUES ('old-txn', 'checking', 20200101, -111, 'groceries', 0, NULL, 0);"]
        for index in 0..<110 {
            inserts.append(
                "INSERT INTO transactions (id, acct, date, amount, category, tombstone, parent_id, is_parent) VALUES ('page-\(index)', 'checking', 20260715, -100, 'groceries', 0, NULL, 0);"
            )
        }
        let bundle = try await fixtures.makeOpenedWritableStoreBundle(
            additionalFixtureSQL: inserts.joined(separator: "\n")
        )
        let session = ShortcutsBudgetSession(appState: try fixtures.makeAppState(for: bundle))
        let entity = try await session.transaction(id: "old-txn")
        #expect(entity.id == "old-txn")
        let resolved = try await session.transactions(ids: ["old-txn", "missing"])
        #expect(resolved.map(\.id) == ["old-txn"])
    }

    @Test func splitParentNotesAndClearedPreserveChildren() async throws {
        let session = try await makeSplitSession()
        let updated = try await ShortcutTransactionCommand.update(
            .init(transactionID: "split-parent", notes: "Kept split"),
            session: session
        )
        #expect(updated.notes == "Kept split")
        #expect(try await session.actualTransaction(id: "split-a").parentID == "split-parent")
        #expect(try await session.actualTransaction(id: "split-b").parentID == "split-parent")

        let cleared = try await ShortcutTransactionCommand.setCleared(
            transactionID: "split-parent",
            cleared: true,
            session: session
        )
        #expect(cleared.cleared)
        #expect(try await session.actualTransaction(id: "split-a").id == "split-a")
        #expect(try await session.actualTransaction(id: "split-b").id == "split-b")
    }

    // Setting Cleared or notes on a row with no payee must not turn the display
    // fallback "Unknown" into a payee the edit then creates.
    @Test(arguments: ["plain-txn", "empty-payee-txn", "split-parent"])
    func clearingAPayeelessTransactionKeepsItPayeeless(transactionID: String) async throws {
        let bundle = try await fixtures.makeOpenedWritableStoreBundle(
            additionalFixtureSQL: """
            INSERT INTO transactions (id, acct, date, amount, category, tombstone, parent_id, is_parent, isChild, description)
                VALUES ('plain-txn', 'checking', 20260712, -1500, NULL, 0, NULL, 0, 0, NULL);
            INSERT INTO transactions (id, acct, date, amount, category, tombstone, parent_id, is_parent, isChild, description)
                VALUES ('empty-payee-txn', 'checking', 20260712, -1600, NULL, 0, NULL, 0, 0, '');
            INSERT INTO transactions (id, acct, date, amount, category, tombstone, parent_id, is_parent, isChild)
                VALUES ('split-parent', 'checking', 20260710, -5000, NULL, 0, NULL, 1, 0);
            INSERT INTO transactions (id, acct, date, amount, category, tombstone, parent_id, is_parent, isChild)
                VALUES ('split-a', 'checking', 20260710, -2000, 'groceries', 0, 'split-parent', 0, 1);
            INSERT INTO transactions (id, acct, date, amount, category, tombstone, parent_id, is_parent, isChild)
                VALUES ('split-b', 'checking', 20260710, -3000, 'utilities', 0, 'split-parent', 0, 1);
            """
        )
        let session = ShortcutsBudgetSession(appState: try fixtures.makeAppState(for: bundle))
        let database = try bundle.store.requireDatabase(for: "group-1")
        #expect(try await database.pendingLocalSyncMessages().isEmpty)

        let cleared = try await ShortcutTransactionCommand.setCleared(
            transactionID: transactionID,
            cleared: true,
            session: session
        )

        #expect(cleared.cleared)
        #expect(try await session.actualTransaction(id: transactionID).payee == nil)
        // No payee cell on the row, and no new payee.
        let queued = try await database.pendingLocalSyncMessages().map(\.message)
        #expect(Set(queued.map { "\($0.dataset).\($0.column)" }) == ["transactions.cleared"])
    }

    @Test func splitStructureChangesFailInsteadOfCorrupting() async throws {
        let session = try await makeSplitSession()

        await #expect(throws: ShortcutsError.unsupportedSplit) {
            _ = try await ShortcutTransactionCommand.update(
                .init(transactionID: "split-parent", amountMinorUnits: 9_000),
                session: session
            )
        }
        await #expect(throws: ShortcutsError.unsupportedSplit) {
            _ = try await ShortcutTransactionCommand.update(
                .init(transactionID: "split-a", notes: "child"),
                session: session
            )
        }
        await #expect(throws: ShortcutsError.unsupportedSplit) {
            _ = try await ShortcutTransactionCommand.setCleared(
                transactionID: "split-b",
                cleared: true,
                session: session
            )
        }
        await #expect(throws: ShortcutsError.unsupportedSplit) {
            _ = try await ShortcutTransactionCommand.categorize(
                transactionID: "split-parent",
                categoryID: "groceries",
                session: session
            )
        }
        await #expect(throws: ShortcutsError.unsupportedSplit) {
            _ = try await ShortcutTransactionCommand.delete(
                transactionID: "split-a",
                session: session
            )
        }

        #expect(try await session.actualTransaction(id: "split-parent").isParent)
        #expect(try await session.actualTransaction(id: "split-a").amount == -2_000)
        #expect(try await session.actualTransaction(id: "split-b").amount == -3_000)
    }

    @Test func splitParentWithOneChildPreservesThatChild() async throws {
        let (session, _) = try await makeSession(
            extraSQL: """
            INSERT INTO transactions (id, acct, date, amount, category, tombstone, parent_id, is_parent, isChild, notes, description)
                VALUES ('one-parent', 'checking', 20260711, -3000, NULL, 0, NULL, 1, 0, NULL, NULL);
            INSERT INTO transactions (id, acct, date, amount, category, tombstone, parent_id, is_parent, isChild, notes, description)
                VALUES ('one-child', 'checking', 20260711, -3000, 'groceries', 0, 'one-parent', 0, 1, 'keep-me', 'coffee');
            """
        )
        let updated = try await ShortcutTransactionCommand.update(
            .init(transactionID: "one-parent", notes: "parent note"),
            session: session
        )
        let child = try await session.actualTransaction(id: "one-child")
        #expect(updated.notes == "parent note")
        #expect(child.parentID == "one-parent")
        #expect(child.category == "groceries")
        #expect(child.notes == "keep-me")
        #expect(child.payee == "coffee")
        #expect(child.amount == -3_000)
    }

    @Test func categorizingSplitChildDoesNotFlattenTheFamily() async throws {
        let session = try await makeSplitSession()
        let updated = try await ShortcutTransactionCommand.categorize(
            transactionID: "split-a",
            categoryID: "utilities",
            session: session
        )
        let child = try await session.actualTransaction(id: "split-a")
        let sibling = try await session.actualTransaction(id: "split-b")
        let parent = try await session.actualTransaction(id: "split-parent")
        #expect(updated.id == "split-a")
        #expect(child.category == "utilities")
        #expect(child.isChild)
        #expect(child.parentID == "split-parent")
        #expect(sibling.category == "utilities")
        #expect(sibling.isChild)
        #expect(sibling.amount == -3_000)
        #expect(parent.isParent)
        #expect(parent.subtransactions.count == 2)
    }

    @Test func logAppliesImportedSplitRuleFamily() async throws {
        let (session, _) = try await makeSession(
            extraSQL: """
            CREATE TABLE rules (
                id TEXT PRIMARY KEY,
                conditions TEXT,
                actions TEXT,
                tombstone INTEGER
            );
            INSERT INTO rules VALUES (
                'shortcut-split-rule',
                '[{"op":"is","field":"description","value":"coffee"}]',
                '[{"op":"set-split-amount","value":4000,"options":{"method":"fixed-amount","splitIndex":1}},{"op":"set","field":"category","value":"groceries","options":{"splitIndex":1}},{"op":"set-split-amount","value":0,"options":{"method":"remainder","splitIndex":2}},{"op":"set","field":"category","value":"utilities","options":{"splitIndex":2}}]',
                0
            );
            """
        )
        let transaction = try await ShortcutTransactionCommand.log(
            .init(
                amountMinorUnits: 10_000,
                direction: .spend,
                accountID: "checking",
                payeeID: "coffee",
                payeeName: "Coffee Shop"
            ),
            session: session
        )
        let parent = try await session.actualTransaction(id: transaction.id)
        #expect(parent.isParent)
        #expect(parent.subtransactions.map { $0.amount ?? 0 } == [4_000, -14_000])
        #expect(parent.subtransactions.map(\.category) == ["groceries", "utilities"])
    }

    @Test func deletingSplitParentRemovesTheWholeSplit() async throws {
        let session = try await makeSplitSession()
        _ = try await ShortcutTransactionCommand.delete(transactionID: "split-parent", session: session)
        await #expect(throws: ShortcutsError.transactionNotFound) {
            _ = try await session.actualTransaction(id: "split-parent")
        }
        await #expect(throws: ShortcutsError.transactionNotFound) {
            _ = try await session.actualTransaction(id: "split-a")
        }
        await #expect(throws: ShortcutsError.transactionNotFound) {
            _ = try await session.actualTransaction(id: "split-b")
        }
    }

    @Test(arguments: [
        ("12,50 coffee in Checking", "Checking Plus", false),
        ("transfer 12,50 from Checking to Savings", "Checking Plus", false),
        ("transfer 12,50 from Savings to checking", "Checking Plus", false),
        ("12,50 coffee in Checking", "Checking", true)
    ])
    func importRespectsClosedExactAccount(text: String, openName: String, succeeds: Bool) async throws {
        let bundle = try await fixtures.makeOpenedWritableStoreBundle(additionalFixtureSQL: """
            UPDATE accounts SET closed = 1 WHERE id = 'checking';
            UPDATE accounts SET name = '\(openName)' WHERE id = 'credit';
            """)
        let session = ShortcutsBudgetSession(appState: try fixtures.makeAppState(for: bundle))
        var expected = Set<String>()
        if succeeds {
            let saved = try await ShortcutTransactionCommand.importFromText(text, session: session)
            let row = try await session.actualTransaction(id: saved.id)
            #expect(row.account == "credit")
            #expect(row.amount == -1_250)
            expected.insert(saved.id)
        } else {
            await #expect(throws: ShortcutsError.accountClosed) {
                try await ShortcutTransactionCommand.importFromText(text, session: session)
            }
        }
        let messages = try fixtures.storedCRDTMessages(at: bundle.fileManager.databaseURL(fileID: "file-1"))
        #expect(Set(messages.filter { $0.dataset == "transactions" }.map(\.row)) == expected)
    }

    @Test(arguments: [
        ("$12.50 coffee", "checking", -1_250, "coffee"),
        ("spent £12 at Cafe in Card 2", "credit", -1_200, "Cafe"),
        ("-$5", "checking", -500, nil),
        ("$-5", "checking", -500, nil)
    ])
    func importFromTextLogsSpend(text: String, accountID: String, amount: Int, payee: String?) async throws {
        let (session, _) = try await makeSession(defaultAccountID: "checking", extraSQL: """
            UPDATE accounts SET name = 'Card' WHERE id = 'savings';
            UPDATE accounts SET name = 'Card 2' WHERE id = 'credit';
            """)
        let saved = try await ShortcutTransactionCommand.importFromText(text, session: session)
        let row = try await session.actualTransaction(id: saved.id)
        #expect(row.account == accountID)
        #expect(row.amount == amount)
        #expect((row.payee == nil) == (payee == nil))
        if let payee { #expect(saved.payee == payee) }
    }

    @Test func categorizingAReconciledTransactionFailsClosedWithAClearMessage() async throws {
        let (session, _) = try await makeSession(
            extraSQL: """
            ALTER TABLE transactions ADD COLUMN reconciled INTEGER;
            UPDATE transactions SET reconciled = 1 WHERE id = 'txn';
            """
        )
        do {
            _ = try await ShortcutTransactionCommand.categorize(
                transactionID: "txn", categoryID: "utilities", session: session
            )
            Issue.record("Shortcuts categorized a reconciled transaction")
        } catch {
            #expect(
                error.localizedDescription
                    == "That transaction is reconciled. Open it in Actualist to change it."
            )
        }
        let unchanged = try await session.actualTransaction(id: "txn")
        #expect(unchanged.category == "groceries")
    }
}
