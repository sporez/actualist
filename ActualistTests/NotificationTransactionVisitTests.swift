import Foundation
import Testing
@testable import Actualist

@MainActor
struct NotificationTransactionVisitTests {
    @Test func outgoingReviewIsSuppressedInEitherDisappearanceOrder() {
        for spendingLeavesFirst in [true, false] {
            let routes = AppRouteCoordinator()
            let account = NotificationTransactionVisit()
            let spending = NotificationTransactionVisit()
            account.appeared(routes: routes)
            _ = routes.armNotification(budgetID: "budget", generation: 1)
            spending.appeared(routes: routes)
            _ = routes.consume()
            if spendingLeavesFirst {
                #expect(!spending.disappeared(spending: true, routes: routes))
            }
            #expect(!account.disappeared(spending: false, routes: routes))
            if !spendingLeavesFirst {
                #expect(!spending.disappeared(spending: true, routes: routes))
            }
            spending.appeared(routes: routes)
            #expect(spending.disappeared(spending: true, routes: routes))
            account.appeared(routes: routes)
            #expect(account.disappeared(spending: false, routes: routes))
        }
    }

    @Test func coldReceiptBindsOnceAndSettingsCannotRouteIntoAReplacement() async throws {
        let fixtures = LocalFirstActualStoreTests()
        let bundle = try await fixtures.makeOpenedWritableStoreBundle()
        bundle.store.reset()
        let state = try fixtures.makeAppState(for: bundle)
        let routes = state.routeCoordinator
        await state.routeToSpendingFromNotification(budgetID: "group-1")
        #expect(routes.notificationReceipt.opening == nil)
        #expect(try await bundle.store.openCachedBudget(bundle.budget))
        state.setupPhase = .ready
        state.budgetDidPresent("group-1")
        let first = try #require(routes.notificationReceipt.opening)
        #expect(first.isCurrent(in: state))
        try await fixtures.reopenSameBudget(bundle)
        state.budgetDidPresent("group-1")
        #expect(routes.notificationReceipt == .finished)
        state.selectedTab = .accounts
        routes.presentSettings()
        await state.routeToSpendingFromNotification(budgetID: "group-1")
        try await fixtures.reopenSameBudget(bundle)
        routes.settingsDidDismiss()
        #expect(state.selectedTab == .accounts)
        #expect(routes.notificationReceipt == .finished)
    }

    @Test func visibleSubsetClearsAcrossAccountsButStaysHighlightedForTheVisit() async throws {
        let fixtures = LocalFirstActualStoreTests()
        let bundle = try await fixtures.makeOpenedWritableStoreBundle(additionalFixtureSQL: """
            INSERT INTO transactions (id, acct, date, amount, tombstone) VALUES
                ('second', 'savings', 20260702, 123, 0), ('older', 'checking', 20260701, 456, 0);
            """)
        var badges: [Int] = []
        let state = try fixtures.makeAppState(for: bundle, applicationBadgeUpdater: { badges.append($0) })
        let model = AccountTransactionsViewModel(scope: .spending)
        let visit = NotificationTransactionVisit()
        visit.appeared(routes: state.routeCoordinator)
        model.searchText = "hidden"
        state.settings.pendingNewTransactionIDsByAccount = [
            "group-1|checking": ["txn", "older"], "group-1|savings": ["second"]
        ]
        await state.routeToSpendingFromNotification(budgetID: "group-1")
        let receipt = state.routeCoordinator.notificationReceipt
        await visit.update(.init(receipt: receipt, isVisible: false), model: model, state: state) {}
        #expect(visit.visibilityChanged(id: "txn", visible: true, state: state) == nil)
        await visit.update(.init(receipt: receipt, isVisible: true), model: model, state: state) {}
        #expect(model.activeFeedQuery == .all)
        #expect(visit.reveal?.rowID == "txn")
        visit.visibilityChanged(id: "second", visible: true, state: state)
        await visit.visibilityChanged(id: "second", visible: true, state: state)?.value
        let pending = state.pendingNewTransactionIDs(budgetID: "group-1")
        #expect(pending == ["older"])
        #expect(badges.last == 1)
        #expect(state.settingsStore.load().pendingNewTransactionIDsByAccount == ["group-1|checking": ["older"]])
        let database = try #require(bundle.store.database)
        #expect(try await PendingNewTransactionSQL.pendingNewTransactionIDsByAccount(in: database) == ["checking": ["older"]])
        let display = model.displayState(
            budgetID: "group-1", repository: state.transactionRepository,
            pendingNewTransactionIDs: visit.highlights(pending: pending, state: state), privacyModeEnabled: false
        )
        #expect(display.groups.flatMap(\.rows).filter(\.isNew).map(\.id) == ["txn", "second", "older"])
        #expect(!visit.disappeared(spending: true, routes: state.routeCoordinator))
        #expect(visit.highlights(pending: pending, state: state) == ["older"])
    }

    @Test func newerTapRejectsLateProjectionAndFailedReviewLeavesMarkerPending() async throws {
        let fixtures = LocalFirstActualStoreTests()
        let bundle = try await fixtures.makeOpenedWritableStoreBundle()
        let state = try fixtures.makeAppState(for: bundle)
        let routes = state.routeCoordinator
        let model = AccountTransactionsViewModel(scope: .spending)
        let visit = NotificationTransactionVisit()
        visit.appeared(routes: routes)
        state.settings.pendingNewTransactionIDsByAccount = ["group-1|checking": ["txn"]]
        await state.routeToSpendingFromNotification(budgetID: "group-1")
        let stale = try #require(routes.notificationReceipt.opening)
        _ = routes.armNotification(budgetID: "group-1", generation: bundle.store.budgetSessionGeneration)
        routes.notificationProjectionReady(for: stale, ids: ["txn"])
        await visit.update(.init(receipt: routes.notificationReceipt, isVisible: true), model: model, state: state) {}
        #expect(visit.visibilityChanged(id: "txn", visible: true, state: state) == nil)
        await state.prepareBackgroundTransactionNotifications()
        let database = try #require(bundle.store.database)
        database.invalidateSessionWrites()
        await visit.update(.init(receipt: routes.notificationReceipt, isVisible: true), model: model, state: state) {}
        let task = try #require(visit.visibilityChanged(id: "txn", visible: true, state: state))
        await task.value
        #expect(state.pendingNewTransactionIDs(budgetID: "group-1") == ["txn"])
        #expect(visit.highlights(pending: ["txn"], state: state) == ["txn"])
        routes.enqueue(.tab(.budget))
        #expect(routes.notificationReceipt == .finished)
    }
}
