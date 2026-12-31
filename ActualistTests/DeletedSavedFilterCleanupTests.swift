import SwiftUI
import Testing
import UIKit
@testable import Actualist

/// A deleted saved filter that is only found by a later read, through the views that observe it.
@MainActor
struct DeletedSavedFilterCleanupTests {
    private static let budgetID = "group-1"
    private static let fixtureSQL = """
        CREATE TABLE transaction_filters (
            id TEXT PRIMARY KEY, name TEXT, conditions TEXT, conditions_op TEXT, tombstone INTEGER
        );
        INSERT INTO transaction_filters VALUES
            ('gone', 'Gone', '[{"field":"account","op":"onBudget","value":"","type":"id"}]', 'and', 0),
            ('other', 'Other', '[{"field":"account","op":"offBudget","value":"","type":"id"}]', 'and', 0);
        """

    enum Screen: CaseIterable, Sendable { case spending, account }
    enum Reference: CaseIterable, Sendable { case list, defaultFilter, both }

    /// The refresh after another device's deletion fails, which announces a change and leaves the filters
    /// unread. The next read succeeds and announces nothing.
    @Test(arguments: Screen.allCases, Reference.allCases)
    func aDeletionFoundByALaterReadIsCleanedUp(_ screen: Screen, _ reference: Reference) async throws {
        let fixtures = LocalFirstActualStoreTests()
        let bundle = try await fixtures.makeOpenedWritableStoreBundle(additionalFixtureSQL: Self.fixtureSQL)
        let store = bundle.store
        let database = try #require(store.database)
        let state = try fixtures.makeAppState(for: bundle)
        let account = ActualAccount(id: "checking", name: "Checking", offbudget: false, closed: false)
        let model = AccountTransactionsViewModel(scope: screen == .spending ? .spending : .account(account))
        _ = try await store.savedFilters.refreshSavedTransactionFilters(budgetID: Self.budgetID)
        let listFilter = reference == .defaultFilter ? "other" : "gone"
        let defaultFilter = reference == .list ? "other" : "gone"
        await model.selectSavedFilter(
            try #require(store.savedFilters.cachedSavedTransactionFilter(id: listFilter, budgetID: Self.budgetID)),
            budgetID: Self.budgetID, repository: state.transactionRepository
        )
        state.setDefaultSpendingFilterID(defaultFilter, budgetID: Self.budgetID)
        let conditions = model.filterSelection.conditions

        // Tells when SwiftUI has seen the failed refresh, so that the later read is an update of its own.
        let sawFailure = TestLatch()
        let window = try Self.window(showing: Self.screen(screen, model: model, state: state) { sawFailure.trip() })
        defer { window.isHidden = true }
        store.seams.readPublicationHook = { site in
            if site == .savedFilters { withUnsafeCurrentTask { $0?.cancel() } }
        }
        let deletion = try await database.applyRemoteSyncMessagesTrackingInserts([ActualSyncDecodedMessage(
            timestamp: "2026-07-04T12:00:00.000Z-0000-00000000000000cc", dataset: "transaction_filters", row: "gone",
            column: "tombstone", serializedValue: "N:1"
        )])
        await Task {
            await #expect(throws: CancellationError.self) {
                try await store.cacheCoherence.apply(deletion.change, database: database, budgetID: Self.budgetID)
            }
        }.value
        store.seams.readPublicationHook = nil
        #expect(await sawFailure.wait(timeout: TestWait.defaultTimeout))
        // Unread is not deleted.
        #expect(model.filterSelection.savedFilterID == listFilter)
        #expect(state.defaultSpendingFilterID(budgetID: Self.budgetID) == defaultFilter)
        let revision = state.dataRevision(of: [.savedFilters])

        _ = try await store.savedFilters.refreshSavedTransactionFilters(budgetID: Self.budgetID)

        #expect(await ObservedTestState {
            model.filterSelection.savedFilterID != "gone" && state.defaultSpendingFilterID(budgetID: Self.budgetID) != "gone"
        }.holds())
        #expect(state.dataRevision(of: [.savedFilters]) == revision)
        #expect(model.filterSelection.savedFilterID == (reference == .defaultFilter ? "other" : nil))
        #expect(state.defaultSpendingFilterID(budgetID: Self.budgetID) == (reference == .list ? "other" : nil))
        #expect(model.filterSelection.conditions == conditions)
    }

    private struct RevisionProbe: View {
        let state: AppState
        let onRevision: () -> Void

        var body: some View {
            Color.clear.onChange(of: state.dataRevision(of: [.savedFilters])) { onRevision() }
        }
    }

    /// The modifier the root view has for Spending, or an account screen's own host.
    @ViewBuilder
    private static func screen(
        _ screen: Screen, model: AccountTransactionsViewModel, state: AppState, onRevision: @escaping () -> Void
    ) -> some View {
        let content = RevisionProbe(state: state, onRevision: onRevision)
        switch screen {
        case .spending: content.modifier(DeletedSavedFilterCleanup(list: model)).environment(state)
        case .account:
            content.modifier(TransactionFilterPresentationHost(
                presentation: TransactionFilterPresentation(), viewModel: model, asksHere: true
            )).environment(state)
        }
    }

    private static func window(showing view: some View) throws -> UIWindow {
        let window = UIWindow(windowScene: try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first))
        window.rootViewController = UIHostingController(rootView: view)
        window.isHidden = false
        window.layoutIfNeeded()
        return window
    }
}
