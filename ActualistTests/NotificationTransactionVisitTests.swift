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
        let spending = SpendingVisit()
        let model = spending.model
        let visit = spending.review
        let host = UUID()
        _ = spending.mount(host, state: state)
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
        // A host replacement while Spending is still selected.
        spending.centered("second", in: host)
        let next = UUID()
        #expect(spending.mount(next, state: state) == "second")
        spending.unmount(host)
        #expect(visit.highlights(pending: pending, state: state) == ["txn", "second", "older"])
        #expect(state.routeCoordinator.notificationReceipt == receipt)
        state.selectedTab = .budget
        spending.leave(state: state)
        #expect(visit.highlights(pending: pending, state: state) == ["older"])
    }

    @Test(arguments: [false, true], [29, 30, 31])
    func returningFromBackground(alert: Bool, seconds: Int) async throws {
        let fixtures = LocalFirstActualStoreTests()
        let bundle = try await fixtures.makeOpenedWritableStoreBundle(additionalFixtureSQL: """
            INSERT INTO transactions (id, acct, date, amount, tombstone) VALUES ('older', 'checking', 20260701, 456, 0);
            """)
        let state = try fixtures.makeAppState(for: bundle)
        state.selectedTab = .spending
        state.settings.pendingNewTransactionIDsByAccount = ["group-1|checking": ["txn", "older"]]
        let start = ContinuousClock.now
        let elapsed = TestLatch()
        let list = SpendingVisit { elapsed.isOpen ? start.advanced(by: .seconds(seconds)) : start }
        let host = UUID()
        _ = list.mount(host, state: state)
        if alert { await state.routeToSpendingFromNotification(budgetID: "group-1") }
        await list.review.update(.init(receipt: state.routeCoordinator.notificationReceipt, isVisible: true),
                                 model: list.model, state: state) {}
        list.visibilityChanged("txn", visible: true, in: host, state: state, presented: true)
        await list.review.visibilityChanged(id: "txn", visible: true, state: state)?.value
        if alert {
            state.settings.pendingNewTransactionIDsByAccount["group-1|checking", default: []].append("later")
            list.visibilityChanged("later", visible: true, in: host, state: state, presented: true)
        }
        list.enteredBackground()
        list.unmount(host)
        let folded = UUID()
        _ = list.mount(folded, state: state)
        list.visibilityChanged("older", visible: true, in: folded, state: state, presented: false)
        elapsed.trip()
        list.enteredBackground()
        await list.returned(state: state)?.value
        let pending = state.pendingNewTransactionIDs(budgetID: "group-1")
        var expected: Set<String> = ["older"]
        if seconds < 30 { expected.insert(alert ? "later" : "txn") }
        #expect(pending == expected)
        if seconds < 30 { expected.insert("txn") }
        #expect(list.review.highlights(pending: pending, state: state) == expected)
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
