import Foundation
import GRDB
import Security
import SwiftUI
import Testing
import ZIPFoundation
@testable import Actualist

extension LocalFirstActualStoreTests {
    @Test func createAccountLocallyWritesAccountTransferPayeeAndOutboxMessages() async throws {
        let store = try await makeOpenedWritableStore()

        try await store.accounts.createAccountAndRefresh(
            budgetID: "group-1",
            name: "Travel Checking",
            offbudget: false
        )

        let accounts = store.accounts.accountDisplays(budgetID: "group-1")
        let account = try #require(accounts.map(\.account).first { $0.name == "Travel Checking" })
        let accountDisplay = try #require(accounts.first { $0.account.id == account.id })
        let database = try #require(store.database)
        let transferPayee = try #require(
            try await PayeeSQL.fetchPayees(in: database).first { $0.transferAccount == account.id }
        )

        #expect(!account.offbudget)
        #expect(!account.closed)
        #expect(accountDisplay.balance == 0)
        #expect(transferPayee.name.isEmpty)
        #expect(try await store.pendingLocalSyncMessageCount(budgetID: "group-1") > 0)
    }

    @Test func createAccountOutboxOnlyWritesKnownAccountColumns() async throws {
        let store = try await makeOpenedWritableStore()

        try await store.accounts.createAccountAndRefresh(
            budgetID: "group-1",
            name: "Travel Checking",
            offbudget: false
        )

        let database = try #require(store.database)
        let pending = try await database.pendingLocalSyncMessages()
        let accountColumns = Set(
            pending.compactMap { message in
                message.message.dataset == "accounts" ? message.message.column : nil
            }
        )

        #expect(accountColumns.isSubset(of: ["name", "offbudget", "closed", "tombstone", "sort_order"]))
        #expect(accountColumns.contains("name"))
        #expect(!pending.contains { $0.message.dataset == "account_groups" })
        #expect(!pending.contains { $0.message.column == "account_group_id" })
    }

    @Test func createAccountAfterUnknownAccountGroupMessagesDoesNotEmitThoseFields() async throws {
        let store = try await makeOpenedWritableStore()
        let database = try #require(store.database)
        let groupName = ActualSyncDecodedMessage(
            timestamp: "2026-07-04T12:34:56.789Z-0000-remote",
            dataset: "account_groups",
            row: "group-cash",
            column: "name",
            serializedValue: LocalFirstSyncValue.string("Cash").serialized
        )
        let membership = ActualSyncDecodedMessage(
            timestamp: "2026-07-04T12:34:57.789Z-0000-remote",
            dataset: "accounts",
            row: "checking",
            column: "account_group_id",
            serializedValue: LocalFirstSyncValue.string("group-cash").serialized
        )

        #expect(try await database.applyRemoteSyncMessages([groupName, membership]) == 2)

        try await store.accounts.createAccountAndRefresh(
            budgetID: "group-1",
            name: "New Cash",
            offbudget: false
        )

        let pending = try await database.pendingLocalSyncMessages()
        let stored = try storedCRDTMessages(at: await database.databaseURL)
        let checking = try #require(
            try await AccountSQL.fetchAccounts(in: database).first { $0.id == "checking" }
        )

        #expect(stored.contains(groupName))
        #expect(stored.contains(membership))
        #expect(!pending.contains { $0.message.dataset == "account_groups" })
        #expect(!pending.contains { $0.message.column == "account_group_id" })
        #expect(checking.name == "Checking")
        #expect(checking.accountGroupId == "group-cash")
        #expect(try sqliteTables(at: await database.databaseURL).contains("account_groups"))
        #expect(try sqliteColumns("accounts", at: await database.databaseURL).contains("account_group_id"))
    }

    @Test func createOffBudgetAccountLocallyMarksAccountAsOffBudget() async throws {
        let store = try await makeOpenedWritableStore()

        try await store.accounts.createAccountAndRefresh(
            budgetID: "group-1",
            name: "Brokerage",
            offbudget: true
        )

        let account = try #require(
            store.accounts.accountDisplays(budgetID: "group-1").map(\.account).first { $0.name == "Brokerage" }
        )

        #expect(account.offbudget)
        #expect(!account.closed)
    }

    @Test func localWriteOutboxSurvivesReopeningCachedBudget() async throws {
        let bundle = try await makeOpenedWritableStoreBundle()

        _ = try await bundle.store.budget.assignCategoryBudgetAndRefresh(expectedMode: nil,
            categoryID: "groceries",
            budgeted: 62_500,
            budgetID: "group-1",
            month: "2026-07"
        ) {}
        let pendingCount = try await bundle.store.pendingLocalSyncMessageCount(budgetID: "group-1")

        let reopened = LocalFirstActualStore(
            keychain: KeychainStore(
                service: "com.sporez.actualist.tests",
                account: UUID().uuidString
            ),
            fileManager: bundle.fileManager
        )
        _ = try await reopened.openCachedBudget(bundle.budget)

        #expect(pendingCount > 0)
        #expect(try await reopened.pendingLocalSyncMessageCount(budgetID: "group-1") == pendingCount)
    }

    @Test func refreshDrainsPendingLocalOutboxMessages() async throws {
        let transport = RecordingSyncTransport()
        let bundle = try await makeOpenedWritableStoreBundle { _ in transport }
        try bundle.keychain.saveActualSyncToken("token")

        _ = try await bundle.store.budget.assignCategoryBudgetAndRefresh(expectedMode: nil,
            categoryID: "groceries",
            budgeted: 62_500,
            budgetID: "group-1",
            month: "2026-07"
        ) {}
        let pendingCount = try await bundle.store.pendingLocalSyncMessageCount(budgetID: "group-1")

        try await bundle.store.refresh(budgetID: "group-1", serverURLString: "https://sync.example")

        #expect(pendingCount > 0)
        #expect(try await bundle.store.pendingLocalSyncMessageCount(budgetID: "group-1") == 0)
        #expect(bundle.store.syncStatus(budgetID: "group-1")?.pendingLocalMessageCount == 0)
        #expect(bundle.store.syncStatus(budgetID: "group-1")?.lastError == nil)
        #expect(await transport.messageCounts() == [pendingCount, 0, 0])
    }

    @Test func successfulHTTPWithoutServerConfirmationKeepsPendingOutboxRows() async throws {
        let transport = RecordingSyncTransport(dropsUploadedMessages: true)
        let bundle = try await makeOpenedWritableStoreBundle { _ in transport }
        try bundle.keychain.saveActualSyncToken("token")

        _ = try await bundle.store.budget.assignCategoryBudgetAndRefresh(expectedMode: nil,
            categoryID: "groceries",
            budgeted: 62_500,
            budgetID: "group-1",
            month: "2026-07"
        ) {}
        let pendingCount = try await bundle.store.pendingLocalSyncMessageCount(budgetID: "group-1")

        await #expect(throws: LocalFirstError.syncUploadNotConfirmed(pendingCount)) {
            try await bundle.store.refresh(budgetID: "group-1", serverURLString: "https://sync.example")
        }

        #expect(pendingCount > 0)
        #expect(try await bundle.store.pendingLocalSyncMessageCount(budgetID: "group-1") == pendingCount)
        #expect(bundle.store.syncStatus(budgetID: "group-1")?.lastError?.contains("did not confirm") == true)
        #expect(await transport.messageCounts() == [pendingCount, 0])
    }

    @Test func failedRefreshKeepsPendingOutboxRowsForRetry() async throws {
        let transport = RecordingSyncTransport(shouldFail: true)
        let bundle = try await makeOpenedWritableStoreBundle { _ in transport }
        try bundle.keychain.saveActualSyncToken("token")

        _ = try await bundle.store.budget.assignCategoryBudgetAndRefresh(expectedMode: nil,
            categoryID: "groceries",
            budgeted: 62_500,
            budgetID: "group-1",
            month: "2026-07"
        ) {}
        let pendingCount = try await bundle.store.pendingLocalSyncMessageCount(budgetID: "group-1")

        await #expect(throws: LocalFirstTestSyncError.failed) {
            try await bundle.store.refresh(budgetID: "group-1", serverURLString: "https://sync.example")
        }
        let fileID = try #require(bundle.budget.localFirstFileID)
        let database = try await TestDatabaseFixtures.openedDatabase(at: bundle.fileManager.databaseURL(fileID: fileID))
        let pending = try await database.pendingLocalSyncMessages()

        #expect(pendingCount > 0)
        #expect(pending.count == pendingCount)
        #expect(pending.allSatisfy { $0.attemptCount == 1 })
        #expect(pending.allSatisfy { ($0.lastError ?? "").isEmpty == false })
        #expect(bundle.store.syncStatus(budgetID: "group-1")?.pendingLocalMessageCount == pendingCount)
    }

    @Test func unknownServerRejectionKeepsMessagesAndPersistsOnlySafeError() async throws {
        let primary = ErroringSyncTransport(error: .serverRejected(status: 500, reason: .unknown))
        let bundle = try await makeOpenedWritableStoreBundle(syncTransportFactory: { _ in primary })
        try bundle.keychain.saveActualSyncToken("synthetic-token")
        _ = try await bundle.store.budget.assignCategoryBudgetAndRefresh(expectedMode: nil,
            categoryID: "groceries", budgeted: 62_500, budgetID: "group-1", month: "2026-07") {}
        let database = try #require(bundle.store.database)
        let pendingBefore = try await database.pendingLocalSyncMessages().map(\.message)
        #expect(!pendingBefore.isEmpty)

        await #expect(throws: ActualAPIError.self) {
            try await bundle.store.refresh(budgetID: "group-1", serverURLString: "https://sync.example")
        }

        let pendingAfter = try await database.pendingLocalSyncMessages()
        #expect(pendingAfter.map(\.message) == pendingBefore)
        #expect(pendingAfter.allSatisfy { $0.attemptCount == 1 })
        #expect(pendingAfter.allSatisfy { $0.lastError == ActualServerErrorCategory.unknown.description })
        #expect(bundle.store.syncStatus(budgetID: "group-1")?.lastError == ActualServerErrorCategory.unknown.description)
        let month = try await BudgetMonthSQL.fetchBudgetMonth(month: "2026-07", in: database)
        #expect(month.categoryGroups.flatMap(\.categories).first { $0.id == "groceries" }?.budgeted == 62_500)

        let queue = try DatabaseQueue(path: (await database.databaseURL).path)
        try await queue.write { db in
            try db.execute(sql: "UPDATE actualist_outbox SET last_error = ?", arguments: ["unlabeled-token-qq7"])
        }
        let sanitized = try await database.pendingLocalSyncMessages()
        #expect(sanitized.map(\.message) == pendingBefore)
        #expect(sanitized.allSatisfy { $0.lastError == SafeSyncDiagnostic.previousFailure })
        let stored = try await queue.read { db in
            try String.fetchOne(db, sql: "SELECT last_error FROM actualist_outbox LIMIT 1")
        }
        #expect(stored == "unlabeled-token-qq7")
    }

    @Test func refusedRedirectDuringFlushKeepsLocalBudgetAndOutboxWithoutFallback() async throws {
        let fallback = RecordingSyncTransport()
        let primary = ErroringSyncTransport(error: .redirectRefused)
        let bundle = try await makeOpenedWritableStoreBundle(syncTransportFactory: { url in
            url.host == "fallback.example" ? (fallback as any ActualSyncTransport) : primary
        })
        bundle.store.fallbackServerURLString = "https://fallback.example"
        try bundle.keychain.saveActualSyncToken("token")

        _ = try await bundle.store.budget.assignCategoryBudgetAndRefresh(expectedMode: nil,
            categoryID: "groceries", budgeted: 62_500, budgetID: "group-1", month: "2026-07"
        ) {}
        let database = try #require(bundle.store.database)
        let pendingBefore = try await database.pendingLocalSyncMessages().map { $0.message }
        #expect(!pendingBefore.isEmpty)

        do {
            try await bundle.store.refresh(budgetID: "group-1", serverURLString: "https://primary.example")
            Issue.record("Expected redirect refusal")
        } catch ActualAPIError.redirectRefused {
            // The endpoint change must be explicit, not an automatic fallback.
        }

        let pendingAfter = try await database.pendingLocalSyncMessages().map { $0.message }
        #expect(pendingAfter == pendingBefore)
        #expect(try await bundle.store.pendingLocalSyncMessageCount(budgetID: "group-1") == pendingBefore.count)
        #expect(bundle.store.syncStatus(budgetID: "group-1")?.lastError == ActualAPIError.redirectRefused.localizedDescription)
        #expect(bundle.store.lastSyncEndpoint == .primary)
        #expect(await fallback.messageCounts().isEmpty)
        let month = try await bundle.store.budgetMonth(budgetID: "group-1", selectedMonth: "2026-07")
        let groceries = month.month.categoryGroups.flatMap(\.categories).first { $0.id == "groceries" }
        let storedMonth = try await BudgetMonthSQL.fetchBudgetMonth(month: "2026-07", in: database)
        let storedGroceries = storedMonth.categoryGroups.flatMap(\.categories).first { $0.id == "groceries" }
        #expect(groceries?.budgeted == 62_500)
        #expect(storedGroceries?.budgeted == 62_500)
    }

    @Test func scheduledFlushRetriesTransientFailureAndConfirmsUpload() async throws {
        let transport = RecordingSyncTransport(failureCount: 1)
        let bundle = try await makeOpenedWritableStoreBundle(
            syncTransportFactory: { _ in transport },
            pendingLocalMessageFlushRetryDelays: [.zero, .milliseconds(50)]
        )
        try bundle.keychain.saveActualSyncToken("token")

        _ = try await bundle.store.budget.assignCategoryBudgetAndRefresh(expectedMode: nil,
            categoryID: "groceries",
            budgeted: 62_500,
            budgetID: "group-1",
            month: "2026-07"
        ) {}
        let pendingCount = try await bundle.store.pendingLocalSyncMessageCount(budgetID: "group-1")

        let database = try #require(bundle.store.database)
        bundle.store.openedServerURLString = "https://sync.example"
        await bundle.store.schedulePendingLocalMessageFlush(database: database, budgetID: "group-1")
        await bundle.store.syncLane?.scheduledFlushTask?.value

        #expect(pendingCount > 0)
        #expect(try await bundle.store.pendingLocalSyncMessageCount(budgetID: "group-1") == 0)
        #expect(bundle.store.syncStatus(budgetID: "group-1")?.lastUploadedMessageCount == pendingCount)
        #expect(bundle.store.syncStatus(budgetID: "group-1")?.lastError == nil)
        #expect(await transport.messageCounts() == [pendingCount, 0])
    }

    @Test func concurrentRefreshesCoalescePendingOutboxFlushes() async throws {
        let transport = RecordingSyncTransport(delayNanoseconds: 80_000_000)
        let bundle = try await makeOpenedWritableStoreBundle { _ in transport }
        try bundle.keychain.saveActualSyncToken("token")

        _ = try await bundle.store.budget.assignCategoryBudgetAndRefresh(expectedMode: nil,
            categoryID: "groceries",
            budgeted: 62_500,
            budgetID: "group-1",
            month: "2026-07"
        ) {}
        _ = try await bundle.store.budget.moveMoneyAndRefresh(expectedMode: nil,
            command: BudgetMoveMoneyCommand(
                fromCategoryID: "groceries",
                toCategoryID: "utilities",
                amount: 2_500
            ),
            budgetID: "group-1",
            month: "2026-07"
        ) {}
        _ = try await bundle.store.transactions.createTransactionAndRefresh(
            TransactionDraft(
                accountID: "checking",
                date: try makeDate(year: 2026, month: 7, day: 16),
                amountMinorUnits: -450,
                payeeID: "coffee",
                payeeName: "Coffee Shop",
                categoryID: "groceries",
                notes: nil,
                cleared: false,
                isTransfer: false
            ),
            budgetID: "group-1"
        ) {}
        let pendingCount = try await bundle.store.pendingLocalSyncMessageCount(budgetID: "group-1")

        let firstRefresh = Task { @MainActor in
            try await bundle.store.refresh(budgetID: "group-1", serverURLString: "https://sync.example")
        }
        let secondRefresh = Task { @MainActor in
            try await bundle.store.refresh(budgetID: "group-1", serverURLString: "https://sync.example")
        }
        try await firstRefresh.value
        try await secondRefresh.value

        let messageCounts = await transport.messageCounts()
        let nonEmptyFlushes = messageCounts.filter { $0 > 0 }
        #expect(pendingCount > 0)
        #expect(try await bundle.store.pendingLocalSyncMessageCount(budgetID: "group-1") == 0)
        #expect(nonEmptyFlushes == [pendingCount])
    }
}
