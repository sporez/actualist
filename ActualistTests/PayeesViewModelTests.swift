import Foundation
import Testing
@testable import Actualist

@Suite("Payees view model")
@MainActor
struct PayeesViewModelTests {
    private let fixtures = LocalFirstActualStoreTests()

    @Test func secondTriggerWhileAWriteRunsIsRefusedAndOnlyOneWriteHappens() async throws {
        let bundle = try await fixtures.makeOpenedWritableStoreBundle()
        let appState = try fixtures.makeAppState(for: bundle)
        let model = PayeesViewModel()

        let first = Task { await model.create(name: "Alpha Payee", using: appState) }
        let second = Task { await model.create(name: "Beta Payee", using: appState) }
        let results = [await first.value, await second.value]

        try await bundle.store.payees.refreshPayeeManagementSnapshot(budgetID: "group-1")
        let names = try #require(bundle.store.payees.cachedPayeeManagementSnapshot(budgetID: "group-1")).payees.map(\.name)
        #expect(results == [true, false])
        #expect(names.contains("Alpha Payee"))
        #expect(!names.contains("Beta Payee"))
        #expect(!model.isSubmitting)
        #expect(model.successFeedback == 1)
    }

    @Test func undoIsOfferedOnlyWhileAPayeeChangeIsTheNewestAction() async throws {
        let bundle = try await fixtures.makeOpenedWritableStoreBundle()
        let store = bundle.store
        let appState = try fixtures.makeAppState(for: bundle)
        let model = PayeesViewModel()

        await model.load(using: appState)
        #expect(!model.canUndo)
        #expect(await model.create(name: "Bakery", using: appState))
        #expect(model.canUndo)

        _ = try await store.budget.assignCategoryBudgetAndRefresh(
            expectedMode: nil, categoryID: "groceries", budgeted: 62_500, budgetID: "group-1", month: "2026-07"
        ) {}
        await model.load(using: appState)
        #expect(!model.canUndo)

        let assignment = try #require(try await store.history.recentBudgetActions(budgetID: "group-1").first)
        try await store.history.undoBudgetActionAndRefresh(actionID: assignment.id, budgetID: "group-1")
        await model.load(using: appState)
        #expect(await model.undo(using: appState))
        #expect(!model.canUndo)
        #expect(!model.snapshot.payees.contains { $0.name == "Bakery" })
    }

    @Test func blockedUndoShowsItsReasonAndKeepsTheNewerName() async throws {
        let bundle = try await fixtures.makeOpenedWritableStoreBundle()
        let appState = try fixtures.makeAppState(for: bundle)
        let model = PayeesViewModel()
        #expect(await model.rename(payeeID: "coffee", name: "Store", using: appState))
        _ = try await bundle.store.requireDatabase(for: "group-1").applyRemoteSyncMessages([
            ActualSyncDecodedMessage(
                timestamp: "\(SyncTimestamp.wallTimeString(for: Date().addingTimeInterval(60)))-0000-0000000000000002",
                dataset: "payees", row: "coffee", column: "name", serializedValue: "S:Corner Store"
            )
        ])

        #expect(await model.undo(using: appState) == false)
        #expect(model.errorMessage == BudgetActionUndoBlock.payeeChanged.userFacingReason)
        await model.load(using: appState)
        #expect(model.snapshot.payees.first { $0.id == "coffee" }?.name == "Corner Store")
    }
}
