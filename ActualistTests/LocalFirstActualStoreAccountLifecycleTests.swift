import Foundation
import GRDB
import Testing
@testable import Actualist

@MainActor
struct LocalFirstActualStoreAccountLifecycleTests {
    private let support = LocalFirstActualStoreTests()

    @Test func renameRefreshesAccountAndFeedNamesBeforeReturning() async throws {
        let bundle = try await support.makeOpenedWritableStoreBundle()
        let store = bundle.store
        try await store.accounts.refreshAccountsWithBalances(budgetID: "group-1")
        try await store.transactions.refreshTransactions(budgetID: "group-1", scope: .account("checking"), query: TransactionFeedQuery())
        let initialAccount = try #require(store.accounts.accountDisplays(budgetID: "group-1").first { $0.id == "checking" }?.account)
        let feed = AccountTransactionsViewModel(scope: .account(initialAccount))

        let result = try await store.accountLifecycle.renameAccountAndRefresh(
            budgetID: "group-1", command: renameCommand
        )

        guard case .applied(let outcome) = result else {
            Issue.record("Expected a durable rename")
            return
        }
        #expect(!outcome.refreshPending)
        #expect(store.accounts.accountDisplays(budgetID: "group-1").first { $0.id == "checking" }?.account.name == "Daily Spending")
        #expect(store.transactions.cachedTransactions(budgetID: "group-1", scope: .account("checking"), query: TransactionFeedQuery())?.accountNames["checking"] == "Daily Spending")
        #expect(store.payees.cachedPayeeManagementSnapshot(budgetID: "group-1")?.payees
            .first { $0.transferAccountID == "checking" }?.displayName == "Daily Spending")
        #expect(store.history.actionLogDiagnosticStats().count == 1)
        #expect(try await store.pendingLocalSyncMessageCount(budgetID: "group-1") == 1)
        #expect(feed.displayState(
            budgetID: "group-1", repository: store.transactions,
            pendingNewTransactionIDs: [], privacyModeEnabled: false
        ).title == "Daily Spending")
        #expect(feed.displayState(
            budgetID: "group-1", repository: store.transactions,
            pendingNewTransactionIDs: [], privacyModeEnabled: true
        ).title == PrivacyDisplay.sampleName(for: .account, id: "checking"))
    }

    @Test func reopenRefreshesClosedAccountMembershipBeforeReturning() async throws {
        let bundle = try await support.makeOpenedWritableStoreBundle(
            additionalFixtureSQL: "UPDATE accounts SET closed = 1 WHERE id = 'checking';"
        )
        let result = try await bundle.store.accountLifecycle.reopenAccountAndRefresh(
            budgetID: "group-1",
            command: AccountReopenCommand(accountID: "checking", expectedClosed: true)
        )
        guard case .applied(let outcome) = result else {
            Issue.record("Expected a durable reopen")
            return
        }
        #expect(!outcome.refreshPending)
        #expect(!outcome.account.isClosed)
        #expect(bundle.store.payees.cachedPayeeManagementSnapshot(budgetID: "group-1")?.payees
            .first { $0.transferAccountID == "checking" }?.displayName == "Checking")
        #expect(bundle.store.accounts.accountDisplays(budgetID: "group-1").first { $0.id == "checking" }?.account.closed == false)
    }

    // Oracle gap: Wallet links belong to this device and never enter the outbox.
    @Test(arguments: ["empty", "forced", "close", "rollback", "remote"])
    func onlyCommittedLocalDeletionReleasesWalletSource(action: String) async throws {
        let budgetID = "group-1"
        let store = try await support.makeOpenedWritableStoreBundle(
            additionalFixtureSQL: "UPDATE transactions SET amount = 0 WHERE id = 'txn';"
        ).store
        store.openedServerURLString = "https://budget.example.com"
        let opening = try #require(store.session)
        let database = opening.database
        let client = TestWalletClient()
        let wallet = WalletImportWorkflows(store: store, client: client)
        let accountID = action == "empty" ? "savings" : "checking"
        let link = WalletLink(source: client.shared[0], accountID: accountID, cutoff: Date())
        try await wallet.link([link], budgetID: budgetID, generation: wallet.generation)
        let other = WalletLink(source: link.source, accountID: accountID, cutoff: link.cutoff)
        _ = try await WalletLinkSQL.save([other], scope: "other-device", in: database)
        let review = try await store.accountLifecycle.accountLifecycleReview(request: .init(
            budgetID: budgetID, accountID: accountID,
            requestedAction: action == "forced" || action == "rollback"
                ? .forceDelete : .close(destinationAccountID: nil, categoryID: nil)
        ))
        try #require(review.blockers.isEmpty)
        let deletes = action == "empty" || action == "forced"
        switch action {
        case "remote":
            let remote = ActualSyncDecodedMessage(
                timestamp: "2026-07-04T12:00:00.000Z-0000-00000000000000cc", dataset: "accounts",
                row: accountID, column: "tombstone", serializedValue: "N:1"
            )
            let applied = try await database.applyRemoteSyncMessagesTrackingInserts([remote])
            try await store.cacheCoherence.apply(applied.change, database: database, budgetID: budgetID)
        case "rollback":
            let queue = await database.queue
            try await queue.write { db in
                try db.execute(sql: """
                    CREATE TRIGGER reject_delete BEFORE UPDATE OF tombstone ON accounts
                    BEGIN SELECT RAISE(ABORT, 'reject'); END;
                    """)
            }
            await #expect(throws: LocalFirstError.self) {
                try await store.accountLifecycle.commitAccountLifecycleAndRefresh(reviewed: review)
            }
        default:
            guard case .applied(let outcome) = try await store.accountLifecycle.commitAccountLifecycleAndRefresh(reviewed: review) else {
                Issue.record("Expected account change")
                return
            }
            #expect(outcome.operation == (deletes ? .delete : .close))
            #expect(!outcome.refreshPending)
        }
        let remaining = deletes ? [] : [link]
        #expect(try await wallet.snapshot(budgetID: budgetID).links == remaining)
        #expect(opening.walletLinks.value?.links == remaining)
        #expect(try await WalletLinkSQL.links(scope: "other-device", in: database).links == [other])
        let count = action == "forced" ? 3 : (action == "empty" || action == "close" ? 1 : 0)
        #expect(try await database.pendingLocalSyncMessageCount() == count)
        if deletes {
            let replacement = WalletLink(source: link.source, accountID: "credit", cutoff: link.cutoff)
            try await wallet.link([replacement], budgetID: budgetID, generation: wallet.generation)
            #expect(wallet.cachedLinks(budgetID: budgetID)?.links == [replacement])
        }
    }

    @Test func ordinaryCloseRefreshesClosedMembershipBeforeReturning() async throws {
        let bundle = try await support.makeOpenedWritableStoreBundle(
            additionalFixtureSQL: """
                UPDATE transactions SET amount = 0 WHERE id = 'txn';
                ALTER TABLE accounts ADD COLUMN account_id TEXT;
                ALTER TABLE accounts ADD COLUMN account_sync_source TEXT;
                ALTER TABLE accounts ADD COLUMN bank TEXT;
                UPDATE accounts SET account_id = 'remote', bank = 'bank', account_sync_source = 'enableBanking'
                    WHERE id = 'checking';
                """
        )
        let request = AccountLifecycleReviewRequest(
            budgetID: "group-1",
            accountID: "checking",
            requestedAction: .close(destinationAccountID: nil, categoryID: nil)
        )
        let review = try await bundle.store.accountLifecycle.accountLifecycleReview(request: request)

        let opening = try #require(bundle.store.session)
        opening.bankSync.generationByAccount["checking"] = UUID()
        let presentation = AccountLifecyclePresentation.review(review, currency: .usd, privacyModeEnabled: false)
        #expect(presentation.rows.first { $0.id == "bank" }?.value ==
            "The bank connection will be removed. Undo in History cannot bring it back.")

        let result = try await bundle.store.accountLifecycle.commitAccountLifecycleAndRefresh(reviewed: review)

        guard case .applied(let outcome) = result else {
            Issue.record("Expected a durable close")
            return
        }
        #expect(!outcome.refreshPending)
        #expect(outcome.account.isClosed)
        #expect(opening.bankSync.generationByAccount["checking"] == nil)
        #expect(bundle.store.payees.cachedPayeeManagementSnapshot(budgetID: "group-1")?.payees
            .first { $0.transferAccountID == "checking" }?.displayName == "Checking")
        #expect(bundle.store.accounts.accountDisplays(budgetID: "group-1")
            .first { $0.id == "checking" }?.account.closed == true)
    }

    @Test func closeRefreshFailureReportsCommittedRefreshPendingWithoutDuplicateWrite() async throws {
        let (store, hook) = try await makeStoreWithFeedHook(additionalFixtureSQL: """
            UPDATE transactions SET amount = 0 WHERE id = 'txn';
            """)
        let request = AccountLifecycleReviewRequest(
            budgetID: "group-1",
            accountID: "checking",
            requestedAction: .close(destinationAccountID: nil, categoryID: nil)
        )
        let review = try await store.accountLifecycle.accountLifecycleReview(request: request)
        hook.action = { throw LocalFirstTestSyncError.failed }

        let result = try await store.accountLifecycle.commitAccountLifecycleAndRefresh(reviewed: review)

        guard case .applied(let outcome) = result else {
            Issue.record("Refresh failure must retain the committed close")
            return
        }
        #expect(outcome.refreshPending)
        let database = try #require(store.database)
        #expect(try await AccountSQL.fetchAccounts(in: database).first { $0.id == "checking" }?.closed == true)
        #expect(try await database.pendingLocalSyncMessageCount() == 1)
        #expect(try await ActionLogStorageSQL.recentBudgetActions(in: database).count == 1)
    }

    @Test func refreshFailureReturnsCommittedOutcomeAndRetryDoesNotDuplicateHistory() async throws {
        let (store, hook) = try await makeStoreWithFeedHook()
        hook.action = { throw LocalFirstTestSyncError.failed }

        let result = try await store.accountLifecycle.renameAccountAndRefresh(
            budgetID: "group-1", command: renameCommand
        )
        guard case .applied(let outcome) = result else {
            Issue.record("Refresh failure must not disguise a committed write")
            return
        }
        #expect(outcome.refreshPending)
        #expect(AccountLifecyclePresentation.mutationSheet(for: .completed(outcome)) == nil)
        let database = try #require(store.database)
        #expect(try await AccountSQL.fetchAccounts(in: database).first { $0.id == "checking" }?.name == "Daily Spending")
        #expect(try await database.pendingLocalSyncMessageCount() == 1)
        #expect(try await ActionLogStorageSQL.recentBudgetActions(in: database).count == 1)

        hook.action = nil
        let retry = try await store.accountLifecycle.renameAccountAndRefresh(
            budgetID: "group-1", command: renameCommand
        )
        guard case .noChange(let refreshed) = retry else {
            Issue.record("A completed command must be idempotent")
            return
        }
        #expect(!refreshed.refreshPending)
        #expect(AccountLifecyclePresentation.mutationSheet(for: .completed(refreshed)) == nil)
        #expect(try await ActionLogStorageSQL.recentBudgetActions(in: database).count == 1)
        #expect(try await database.pendingLocalSyncMessageCount() == 1)
        #expect(store.transactions.cachedTransactions(budgetID: "group-1", scope: .account("checking"), query: TransactionFeedQuery())?.accountNames["checking"] == "Daily Spending")
    }

    @Test func sessionReplacementDuringRefreshCannotRepublishOldFeedsOrDiagnostics() async throws {
        let (store, hook) = try await makeStoreWithFeedHook()
        let originalDatabase = try #require(store.database)
        let replacement = try await TestDatabaseFixtures.openedDatabase(at: support.makeSQLiteFixture())
        hook.action = { [weak store] in
            store?.closeOpenBudget()
            store?.installTestSession(
                database: replacement,
                budgetID: "replacement-budget",
                fileID: "replacement-file",
                groupID: "replacement-budget"
            )
        }

        let result = try await store.accountLifecycle.renameAccountAndRefresh(
            budgetID: "group-1", command: renameCommand
        )
        guard case .applied(let outcome) = result else {
            Issue.record("The old budget's committed outcome remains durable")
            return
        }
        #expect(outcome.refreshPending)
        #expect(store.openedBudgetID == "replacement-budget")
        #expect(store.accounts.cachedAccountDisplays == nil)
        let counts = store.transactionFeedCache.cachedFeedCounts
        #expect(counts.accounts == 0 && counts.spending == 0)
        #expect(store.transactions.cachedTransactions(budgetID: "replacement-budget", scope: .account("checking"), query: .all) == nil)
        let stats = store.history.actionLogDiagnosticStats()
        #expect(stats.count == 0 && stats.newestAgeSeconds == nil)
        #expect(store.syncLane?.scheduledFlushTask == nil)
        #expect(try await AccountSQL.fetchAccounts(in: originalDatabase).first { $0.id == "checking" }?.name == "Daily Spending")
        #expect(try await originalDatabase.pendingLocalSyncMessageCount() == 1)
    }

    @Test func cancellationBeforeSubmissionDoesNotWrite() async throws {
        let bundle = try await support.makeOpenedWritableStoreBundle()
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await bundle.store.accountLifecycle.renameAccountAndRefresh(
                budgetID: "group-1", command: renameCommand
            )
        }
        await #expect(throws: CancellationError.self) { try await task.value }
        let database = try #require(bundle.store.database)
        #expect(try await AccountSQL.fetchAccounts(in: database).first { $0.id == "checking" }?.name == "Checking")
        #expect(try await database.pendingLocalSyncMessageCount() == 0)
        #expect(try await ActionLogStorageSQL.recentBudgetActions(in: database).isEmpty == true)
    }

    @Test func callerCancellationAfterCommitStillFinishesLocalRefresh() async throws {
        let (store, hook) = try await makeStoreWithFeedHook()
        hook.action = { [weak hook] in hook?.submission?.cancel() }
        let submission = Task {
            try await store.accountLifecycle.renameAccountAndRefresh(budgetID: "group-1", command: renameCommand)
        }
        hook.submission = submission
        let result = try await submission.value
        guard case .applied(let outcome) = result else {
            Issue.record("Post-commit cancellation must retain the durable outcome")
            return
        }
        #expect(submission.isCancelled)
        #expect(!outcome.refreshPending)
        #expect(store.transactions.cachedTransactions(budgetID: "group-1", scope: .account("checking"), query: TransactionFeedQuery())?.accountNames["checking"] == "Daily Spending")
        #expect(store.history.actionLogDiagnosticStats().count == 1)
        #expect(try await store.pendingLocalSyncMessageCount(budgetID: "group-1") == 1)
    }

    private var renameCommand: AccountRenameCommand {
        AccountRenameCommand(
            accountID: "checking", expectedCurrentName: "Checking", newName: "Daily Spending"
        )
    }

    private func makeStoreWithFeedHook(
        additionalFixtureSQL: String = ""
    ) async throws -> (LocalFirstActualStore, FeedHook) {
        let bundle = try await support.makeOpenedWritableStoreBundle(
            additionalFixtureSQL: additionalFixtureSQL
        )
        let hook = FeedHook()
        let store = LocalFirstActualStore(
            keychain: bundle.keychain,
            fileManager: bundle.fileManager
        )
        store.seams.transactionFeedPageReadHook = { _, _, _, _ in try hook.action?() }
        _ = try await store.openCachedBudget(bundle.budget)
        try await store.transactions.refreshTransactions(budgetID: "group-1", scope: .account("checking"), query: TransactionFeedQuery())
        return (store, hook)
    }

    // The existing feed-read seam runs after the account commit. Synchronous
    // actions give these tests a deterministic boundary without waiter timeouts.
    @MainActor
    private final class FeedHook {
        var action: (@MainActor () throws -> Void)?
        var submission: Task<AccountLifecycleMutationResult, Error>?
    }
}
