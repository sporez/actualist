import Foundation
import GRDB
import Security
import SwiftUI
import Testing
import ZIPFoundation
@testable import Actualist

@MainActor
extension LocalFirstActualStoreTests {
    @Test func backgroundRefreshTimeLimitRecordsCleanCompletion() async throws {
        let transport = RecordingSyncTransport(delayNanoseconds: 5_000_000_000)
        let bundle = try await makeOpenedWritableStoreBundle(
            syncTransportFactory: { _ in transport }
        )
        try bundle.keychain.saveActualSyncToken("token")
        let state = try makeAppState(for: bundle)
        state.settings.backgroundTransactionRefreshEnabled = true
        state.setupPhase = .ready
        state.selectedBudget = bundle.budget

        let success = await state.performBackgroundTransactionRefresh(
            timeLimit: .milliseconds(10)
        )

        #expect(!success)
        let run = try #require(state.settings.backgroundRefreshDebug.recentRuns.first)
        #expect(run.completionDate != nil)
        #expect(run.succeeded == false)
        #expect(run.message == "Timed out")
    }

    @Test func coldBackgroundRefreshOpensCachedBudgetAndFlushesPendingOutbox() async throws {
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
        #expect(pendingCount > 0)
        let database = try #require(bundle.store.database)
        try await PendingNewTransactionSQL.recordPendingNewTransactions(.init(
            transactionIDsByAccount: ["checking": ["cold-open-new"]],
            source: .bankSync,
            notificationID: nil,
            notificationAlreadyAcknowledged: true
        ), in: database)

        bundle.store.reset()
        let state = try makeAppState(for: bundle)
        state.settings.backgroundTransactionRefreshEnabled = true

        #expect(state.setupPhase == .restoringBudget)
        #expect(!bundle.store.isOpen(budgetID: "group-1"))

        let success = await state.performBackgroundTransactionRefresh()

        #expect(success)
        #expect(bundle.store.isOpen(budgetID: "group-1"))
        #expect(try await bundle.store.pendingLocalSyncMessageCount(budgetID: "group-1") == 0)
        #expect(await transport.messageCounts().contains(pendingCount))
        let run = try #require(state.settings.backgroundRefreshDebug.recentRuns.first)
        #expect(run.succeeded == true)
        #expect(run.message == "Synced budget; no new transactions")
        #expect(state.settings.pendingNewTransactionIDsByAccount["group-1|checking"] == ["cold-open-new"])
    }

    @Test func refreshSupersededByAForegroundReturnStillPublishesItsNewTransactions() async throws {
        let gate = StubConnectionWaitGate()
        let transport = PendingAlertGatedTransport(gate: gate)
        try await transport.inner.seedServerMessages([
            remoteMessage(index: 0, row: "background-new", column: "acct", value: .string("checking")),
            remoteMessage(index: 1, row: "background-new", column: "amount", value: .int(-4_200))
        ])
        let bundle = try await makeOpenedWritableStoreBundle { _ in transport }
        try bundle.keychain.saveActualSyncToken("token")
        let state = try makeAppState(for: bundle)
        state.settings.backgroundTransactionRefreshEnabled = true
        state.setupPhase = .ready
        state.selectedBudget = bundle.budget

        let background = Task { await state.performBackgroundTransactionRefresh() }
        await gate.waitForEntry()
        // The foreground return reads SQLite before the run records anything.
        await state.prepareBackgroundTransactionNotifications()
        #expect(state.settings.pendingNewTransactionIDsByAccount["group-1|checking"] == nil)
        await gate.release()

        #expect(await background.value)
        #expect(state.settings.pendingNewTransactionIDsByAccount["group-1|checking"] == ["background-new"])
    }

    @Test func notificationTapPublishesNewTransactionsTheProjectionMissed() async throws {
        let bundle = try await makeOpenedWritableStoreBundle()
        let database = try #require(bundle.store.database)
        try await PendingNewTransactionSQL.recordPendingNewTransactions(.init(
            transactionIDsByAccount: ["checking": ["tapped-new"]],
            source: .remoteSync,
            notificationID: "alert-1",
            notificationAlreadyAcknowledged: true
        ), in: database)
        let state = try makeAppState(for: bundle)
        state.settings.backgroundTransactionRefreshEnabled = true
        state.setupPhase = .ready
        state.selectedBudget = bundle.budget
        state.selectedTab = .accounts
        #expect(state.settings.pendingNewTransactionIDsByAccount.isEmpty)

        await state.routeToSpendingFromNotification(budgetID: "group-1")

        #expect(state.selectedTab == .spending)
        #expect(state.settings.pendingNewTransactionIDsByAccount["group-1|checking"] == ["tapped-new"])
    }

    /// Each budget keeps its own alerts and Background Bank Sync: a switch
    /// loads the other budget's, and selecting the open budget again keeps them.
    @Test func eachBudgetKeepsItsBackgroundSettingsAcrossSwitches() async throws {
        let bundle = try await makeOpenedWritableStoreBundle { _ in RecordingSyncTransport() }
        try bundle.keychain.saveActualSyncToken("token")
        let state = try makeAppState(for: bundle)
        await state.beginForegroundSession()
        let first = try #require(state.selectedBudget)
        let second = try installCachedBudget(in: bundle, fileID: "file-2", groupID: "group-2")
        await state.updateBackgroundTransactionRefreshEnabled(true)
        await state.updateBackgroundBankSyncEnabled(true)

        #expect(await state.selectBudgetForCurrentBackend(second) == .opened)
        #expect(!state.settings.backgroundTransactionRefreshEnabled)
        #expect(!state.settings.simplefinBackgroundSyncEnabled)
        await state.updateBackgroundBankSyncEnabled(true)
        #expect(await state.selectBudgetForCurrentBackend(first) == .opened)
        #expect(state.settings.backgroundTransactionRefreshEnabled)
        #expect(state.settings.simplefinBackgroundSyncEnabled)
        #expect(await state.selectBudgetForCurrentBackend(first) == .opened)
        #expect(state.settings.backgroundTransactionRefreshEnabled)
        #expect(state.settings.simplefinBackgroundSyncEnabled)
        #expect(await state.selectBudgetForCurrentBackend(second) == .opened)

        let saved = state.settingsStore.load()
        #expect(!saved.backgroundTransactionRefreshEnabled)
        #expect(saved.simplefinBackgroundSyncEnabled)
        #expect(saved.backgroundPreferencesByBudgetID == [
            "group-1": .init(transactionAlertsEnabled: true, bankSyncEnabled: true),
            "group-2": .init(bankSyncEnabled: true)
        ])
    }

    /// The answer to the notification prompt belongs to the budget that
    /// asked. A switch while it is up leaves the new budget's alerts alone;
    /// an erase leaves nothing to turn on.
    enum LatePermissionAnswer: CaseIterable { case afterSwitch, afterErase }

    @Test(arguments: LatePermissionAnswer.allCases)
    func aLatePermissionAnswerOnlyEnablesTheBudgetThatAsked(_ ending: LatePermissionAnswer) async throws {
        let asked = TestLatch()
        let answer = TestLatch()
        let bundle = try await makeOpenedWritableStoreBundle { _ in RecordingSyncTransport() }
        try bundle.keychain.saveActualSyncToken("token")
        let state = try makeAppState(for: bundle, notificationAuthorizationRequester: {
            asked.trip()
            await answer.wait()
            return true
        })
        await state.beginForegroundSession()
        let second = try installCachedBudget(in: bundle, fileID: "file-2", groupID: "group-2")

        let toggle = Task { await state.updateBackgroundTransactionRefreshEnabled(true) }
        #expect(await asked.wait(onTimeout: { answer.trip() }))
        switch ending {
        case .afterSwitch:
            #expect(await state.selectBudgetForCurrentBackend(second) == .opened)
        case .afterErase:
            await state.disconnectAndEraseLocalData()
        }
        answer.trip()
        await toggle.value

        let saved = state.settingsStore.load()
        #expect(!state.settings.backgroundTransactionRefreshEnabled)
        #expect(!saved.backgroundTransactionRefreshEnabled)
        let asker = ending == .afterSwitch ? BackgroundPreferences(transactionAlertsEnabled: true) : nil
        #expect(saved.backgroundPreferencesByBudgetID["group-1"] == asker)
        #expect(saved.backgroundPreferencesByBudgetID["group-2"] == nil)
    }

    /// The badge counts the open budget's new transactions only, and a
    /// background run that a switch overtakes does not badge its budget.
    @Test func aSwitchDuringABackgroundRunBadgesOnlyTheOpenBudget() async throws {
        let gate = StubConnectionWaitGate()
        let transport = PendingAlertGatedTransport(gate: gate)
        let bundle = try await makeOpenedWritableStoreBundle { _ in transport }
        try bundle.keychain.saveActualSyncToken("token")
        var badges: [Int] = []
        let state = try makeAppState(for: bundle, applicationBadgeUpdater: { badges.append($0) })
        state.settings.backgroundTransactionRefreshEnabled = true
        state.settings.pendingNewTransactionIDsByAccount = [
            "group-1|checking": ["first-1", "first-2"], "group-2|checking": ["second-1"]
        ]
        state.setupPhase = .ready
        state.selectedBudget = bundle.budget
        state.connectionStatus = .online
        let second = try installCachedBudget(in: bundle, fileID: "file-2", groupID: "group-2")

        let background = Task { await state.performBackgroundTransactionRefresh() }
        await gate.waitForEntry()
        let switching = Task { await state.selectBudgetForCurrentBackend(second) }
        #expect(await ObservedTestState { state.connectionStatus == .connecting }.holds())
        await gate.release()

        #expect(await !background.value)
        #expect(await switching.value == .opened)
        #expect(badges == [1])
    }
}

/// Holds the first pull until released, then serves the seeded server messages.
private actor PendingAlertGatedTransport: ActualSyncTransport {
    let gate: StubConnectionWaitGate
    let inner = RecordingSyncTransport()
    private var calls = 0

    init(gate: StubConnectionWaitGate) {
        self.gate = gate
    }

    func sync(data: Data, token: String) async throws -> Data {
        calls += 1
        if calls == 1 { await gate.wait() }
        return try await inner.sync(data: data, token: token)
    }
}
