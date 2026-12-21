import Foundation
import Testing
@testable import Actualist

extension LocalFirstActualStoreTests {
    @Test func localCommitPersistsPendingMarkerAtomically() async throws {
        let bundle = try await makeOpenedWritableStoreBundle()
        let database = try #require(bundle.store.database)
        var builder = LocalFirstSyncMessageBuilder()
        let messages = try await BankSyncRunSQL.makeBankSyncCompletionMessages(
            accountID: "checking",
            lastSyncEpochMilliseconds: nil,
            status: .failed,
            balanceDisposition: .preserve,
            builder: &builder,
            in: database
        )

        _ = try await database.commitLocalSyncMessagesAndEnqueue(
            messages,
            pendingNewTransactions: .init(
                transactionIDsByAccount: ["checking": ["txn"]],
                source: .bankSync,
                notificationID: "opaque-1"
            )
        )

        #expect(try await PendingNewTransactionSQL.pendingNewTransactionIDsByAccount(in: database) == ["checking": ["txn"]])
        #expect(try await PendingNewTransactionSQL.pendingNewTransactionDelivery(in: database)?.notificationID == "opaque-1")
    }

    @Test func failedLocalCommitRollsBackPendingMarker() async throws {
        let bundle = try await makeOpenedWritableStoreBundle()
        let database = try #require(bundle.store.database)
        let invalid = ActualSyncDecodedMessage(
            timestamp: "actualist-pending-test",
            dataset: "missing_dataset",
            row: "txn",
            column: "amount",
            serializedValue: "N:1"
        )

        await #expect(throws: LocalFirstError.self) {
            try await database.commitLocalSyncMessagesAndEnqueue(
                [invalid],
                pendingNewTransactions: .init(
                    transactionIDsByAccount: ["checking": ["txn"]],
                    source: .bankSync,
                    notificationID: "opaque-1"
                )
            )
        }
        #expect(try await PendingNewTransactionSQL.pendingNewTransactionIDsByAccount(in: database).isEmpty)
    }

    @Test func pendingMarkersSurviveDatabaseReopen() async throws {
        let bundle = try await makeOpenedWritableStoreBundle()
        let url = try bundle.fileManager.databaseURL(fileID: "file-1")
        let database = try #require(bundle.store.database)
        try await PendingNewTransactionSQL.recordPendingNewTransactions(.init(
            transactionIDsByAccount: ["checking": ["txn"]],
            source: .remoteSync,
            notificationID: "opaque-1"
        ), in: database)
        bundle.store.closeOpenBudget()

        let late = ["checking": ["late"]]
        await #expect(throws: CancellationError.self) {
            try await PendingNewTransactionSQL.recordPendingNewTransactions(.init(
                transactionIDsByAccount: late, source: .remoteSync, notificationID: "late"
            ), in: database)
        }
        await #expect(throws: CancellationError.self) {
            try await PendingNewTransactionSQL.migrateLegacyPendingNewTransactions(late, in: database)
        }
        await #expect(throws: CancellationError.self) {
            try await PendingNewTransactionSQL.suppressPendingNewTransactionDeliveries(in: database)
        }
        await #expect(throws: CancellationError.self) {
            try await PendingNewTransactionSQL.migrateLegacyAndReviewPendingNewTransactions(
                late, transactionIDs: ["txn"], accountID: nil, in: database
            )
        }
        await #expect(throws: CancellationError.self) {
            try await PendingNewTransactionSQL.acknowledgePendingNewTransactionDelivery(["txn"], in: database)
        }

        let reopened = try await TestDatabaseFixtures.openedDatabase(at: url, localNodeID: "reopened")
        #expect(try await PendingNewTransactionSQL.pendingNewTransactionIDsByAccount(in: reopened) == ["checking": ["txn"]])
        #expect(try await PendingNewTransactionSQL.pendingNewTransactionDelivery(in: reopened)?.notificationID == "opaque-1")
    }

    @Test func reviewPersistsAndSuppressesDeliveryWithoutResurrection() async throws {
        let bundle = try await makeOpenedWritableStoreBundle()
        let database = try #require(bundle.store.database)
        let commit = PendingNewTransactionCommit(
            transactionIDsByAccount: ["checking": ["txn"]],
            source: .bankSync,
            notificationID: "opaque-1"
        )
        try await PendingNewTransactionSQL.recordPendingNewTransactions(commit, in: database)
        #expect(try await PendingNewTransactionSQL.migrateLegacyAndReviewPendingNewTransactions(
            [:], transactionIDs: ["txn"], accountID: "checking", in: database
        ) == 1)
        try await PendingNewTransactionSQL.recordPendingNewTransactions(commit, in: database)

        #expect(try await PendingNewTransactionSQL.pendingNewTransactionIDsByAccount(in: database).isEmpty)
        #expect(try await PendingNewTransactionSQL.pendingNewTransactionDelivery(in: database) == nil)
    }

    @Test func notificationAcknowledgementDoesNotReviewMarker() async throws {
        let bundle = try await makeOpenedWritableStoreBundle()
        let database = try #require(bundle.store.database)
        try await PendingNewTransactionSQL.recordPendingNewTransactions(.init(
            transactionIDsByAccount: ["checking": ["txn"]],
            source: .bankSync,
            notificationID: "opaque-1"
        ), in: database)
        let delivery = try #require(try await PendingNewTransactionSQL.pendingNewTransactionDelivery(in: database))
        try await PendingNewTransactionSQL.acknowledgePendingNewTransactionDelivery(delivery.transactionIDs, in: database)

        #expect(try await PendingNewTransactionSQL.pendingNewTransactionDelivery(in: database) == nil)
        #expect(try await PendingNewTransactionSQL.pendingNewTransactionIDsByAccount(in: database) == ["checking": ["txn"]])
    }

    @Test func legacyProjectionMigratesAcknowledgedAndReconcilesExactly() async throws {
        let bundle = try await makeOpenedWritableStoreBundle()
        let projection = try await bundle.store.pendingTransactions.reconcilePendingNewTransactionProjection(
            budgetID: "group-1",
            legacyStorage: [
                "group-1|checking": ["txn"],
                "other|checking": ["other-1"]
            ]
        )

        #expect(projection["group-1|checking"] == ["txn"])
        #expect(projection["other|checking"] == ["other-1"])
        #expect(try await bundle.store.pendingTransactions.pendingNewTransactionDelivery(budgetID: "group-1") == nil)

        _ = try await bundle.store.pendingTransactions.reviewPendingNewTransactions(
            budgetID: "group-1",
            accountID: "checking",
            transactionIDs: ["txn"],
            projection: projection
        )
        let reconciled = try await bundle.store.pendingTransactions.reconcilePendingNewTransactionProjection(
            budgetID: "group-1",
            legacyStorage: projection
        )
        #expect(reconciled["group-1|checking"] == nil)
        #expect(reconciled["other|checking"] == ["other-1"])
    }

    @Test func reviewBeforePreparationMigratesAndReviewsLegacyMarkerAtomically() async throws {
        let bundle = try await makeOpenedWritableStoreBundle()
        let legacy = ["group-1|checking": ["txn"]]

        let reviewed = try await bundle.store.pendingTransactions.reviewPendingNewTransactions(
            budgetID: "group-1",
            accountID: "checking",
            transactionIDs: ["txn"],
            projection: legacy
        )
        let reconciled = try await bundle.store.pendingTransactions.reconcilePendingNewTransactionProjection(
            budgetID: "group-1",
            legacyStorage: legacy
        )

        #expect(reviewed.clearedCount == 1)
        #expect(reviewed.projection["group-1|checking"] == nil)
        #expect(reconciled["group-1|checking"] == nil)
    }

    @Test func reviewMarksOnlyCapturedIDsAndPreservesNewArrival() async throws {
        let bundle = try await makeOpenedWritableStoreBundle(additionalFixtureSQL: """
            INSERT INTO transactions (id, acct, tombstone) VALUES
                ('arrived-after-disappear', 'checking', 0), ('deleted', 'checking', 1);
            """)
        let database = try #require(bundle.store.database)
        try await PendingNewTransactionSQL.recordPendingNewTransactions(.init(
            transactionIDsByAccount: ["checking": ["txn"]],
            source: .bankSync,
            notificationID: "opaque-1"
        ), in: database)
        let capturedIDs = Set(["txn"])
        try await PendingNewTransactionSQL.recordPendingNewTransactions(.init(
            transactionIDsByAccount: ["checking": ["arrived-after-disappear", "deleted", "missing"]],
            source: .bankSync,
            notificationID: "opaque-2"
        ), in: database)

        let reviewed = try await bundle.store.pendingTransactions.reviewPendingNewTransactions(
            budgetID: "group-1",
            accountID: "checking",
            transactionIDs: capturedIDs,
            projection: ["group-1|checking": Array(capturedIDs)]
        )

        #expect(reviewed.clearedCount == 1)
        #expect(reviewed.projection["group-1|checking"] == ["arrived-after-disappear"])
        #expect(try await PendingNewTransactionSQL.pendingNewTransactionDelivery(in: database)?.transactionIDs == ["arrived-after-disappear"])
    }

    @Test func staleBudgetIdentityRefusesProjection() async throws {
        let bundle = try await makeOpenedWritableStoreBundle()
        await #expect(throws: LocalFirstError.budgetNotOpened) {
            try await bundle.store.pendingTransactions.reconcilePendingNewTransactionProjection(
                budgetID: "other-budget",
                legacyStorage: ["other-budget|checking": ["wrong"]]
            )
        }
    }

    @Test func preparationDoesNotRestoreSettingsAfterSessionIdentityChanges() async throws {
        let bundle = try await makeOpenedWritableStoreBundle()
        let database = try #require(bundle.store.database)
        try await PendingNewTransactionSQL.recordPendingNewTransactions(.init(
            transactionIDsByAccount: ["checking": ["txn"]],
            source: .bankSync,
            notificationID: "opaque-1"
        ), in: database)
        let delay = ManualTestDelay()
        let state = try makeAppState(
            for: bundle,
            notificationAuthorizationRequester: {
                try await delay.sleep(for: .seconds(1))
                return true
            }
        )
        state.settings.backgroundTransactionRefreshEnabled = true
        let preparation = Task { await state.prepareBackgroundTransactionNotifications() }
        _ = try await delay.waitUntilSleeping()
        state.settings.selectedBudgetID = "replacement-budget"
        state.settings.localFirstServerURLString = "https://replacement.example"
        state.settings.backgroundTransactionRefreshEnabled = false
        delay.resume()
        await preparation.value

        #expect(state.settings.selectedBudgetID == "replacement-budget")
        #expect(state.settings.localFirstServerURLString == "https://replacement.example")
        #expect(!state.settings.backgroundTransactionRefreshEnabled)
        #expect(state.settings.pendingNewTransactionIDsByAccount.isEmpty)
    }

    @Test func preparationMergesMarkersAcrossUnrelatedSettingsAndLogChanges() async throws {
        let bundle = try await makeOpenedWritableStoreBundle()
        let database = try #require(bundle.store.database)
        try await PendingNewTransactionSQL.recordPendingNewTransactions(.init(
            transactionIDsByAccount: ["checking": ["txn"]],
            source: .bankSync,
            notificationID: "opaque-1"
        ), in: database)
        let delay = ManualTestDelay()
        let state = try makeAppState(
            for: bundle,
            notificationAuthorizationRequester: {
                try await delay.sleep(for: .seconds(1))
                return true
            }
        )
        state.settings.backgroundTransactionRefreshEnabled = true
        let preparation = Task { await state.prepareBackgroundTransactionNotifications() }
        _ = try await delay.waitUntilSleeping()
        state.settings.theme = .actualPurpleLight
        state.settings.localFirstSyncDebug.totalEventCount = 7
        delay.resume()
        await preparation.value

        #expect(state.settings.theme == .actualPurpleLight)
        #expect(state.settings.localFirstSyncDebug.totalEventCount == 7)
        #expect(state.settings.pendingNewTransactionIDsByAccount["group-1|checking"] == ["txn"])
    }
}
