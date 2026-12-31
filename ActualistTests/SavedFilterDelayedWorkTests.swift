import Foundation
import Testing
@testable import Actualist

/// Saves made through the Saved Filters sheet, held after their commit while something else happens.
/// The filter is always written once. The list and the default follow only when nobody changed them.
@MainActor
struct SavedFilterDelayedWorkTests {
    private static let budgetID = "group-1"
    private static let fixtureSQL = """
        CREATE TABLE transaction_filters (
            id TEXT PRIMARY KEY, name TEXT, conditions TEXT, conditions_op TEXT, tombstone INTEGER
        );
        INSERT INTO transaction_filters VALUES
            ('active', 'Active', '[{"field":"account","op":"onBudget","value":"abc","type":"id"}]', 'and', 0);
        """

    enum Write: CaseIterable, Sendable { case save, saveAsDefault, update, edit }
    enum Meanwhile: CaseIterable, Sendable {
        case nothing, sheetClosed, filterChanged, filterChangedAndCleared, defaultChanged, budgetReopened

        var listFollows: Bool { self == .nothing || self == .sheetClosed || self == .defaultChanged }
    }

    @Test(arguments: Write.allCases, Meanwhile.allCases)
    func aSaveThatWaitedLeavesNewerChoicesAlone(_ write: Write, _ meanwhile: Meanwhile) async throws {
        let fixtures = LocalFirstActualStoreTests()
        let bundle = try await fixtures.makeOpenedWritableStoreBundle(additionalFixtureSQL: Self.fixtureSQL)
        let store = bundle.store
        let state = try fixtures.makeAppState(for: bundle)
        let model = AccountTransactionsViewModel(scope: .spending)
        _ = try await store.savedFilters.refreshSavedTransactionFilters(budgetID: Self.budgetID)
        let active = try #require(store.savedFilters.cachedSavedTransactionFilter(id: "active", budgetID: Self.budgetID))
        let extra = SavedFilterCondition.made([.payee(.equals("p"))])
        var reads: [Task<Void, Never>?] = []
        func change(_ change: (inout TransactionFilterSelection) -> Void) {
            reads.append(model.changeFilters(budgetID: Self.budgetID, repository: state.transactionRepository, change))
        }
        switch write {
        case .save, .saveAsDefault: change { $0.apply(TransactionFilterDraft(conditions: extra)) }
        case .update:
            change { $0.replace(with: .saved(active)) }
            change { $0.apply(TransactionFilterDraft(conditions: $0.conditions + extra)) }
        case .edit: change { $0.replace(with: .saved(active)) }
        }
        let presentation = SavedTransactionFiltersPresentation()
        presentation.present(viewModel: model, appState: state)
        let sheet = try #require(presentation.coordinator)
        await sheet.load()

        let entered = TestLatch()
        let released = TestLatch()
        store.seams.savedFilterAfterCommitHook = {
            entered.trip()
            await released.wait()
        }
        defer { store.seams.savedFilterAfterCommitHook = nil }
        let task = Task {
            switch write {
            case .save, .saveAsDefault:
                sheet.nameDraft = "New"
                sheet.setsCreatedFilterAsDefault = write == .saveAsDefault
                await sheet.saveCurrentConditions()
            case .update: await sheet.updateActiveFilter()
            case .edit:
                sheet.beginEdit(active)
                guard let edit = sheet.filterBeingEdited else { return }
                edit.workflow.drafts[3].identifier.toggle("p")
                _ = await sheet.confirmEdit(edit)
            }
        }
        guard await entered.wait(timeout: TestWait.defaultTimeout, onTimeout: { released.trip() }) else {
            await task.value
            Issue.record("The save did not reach its gate")
            return
        }
        switch meanwhile {
        case .nothing: break
        case .sheetClosed: presentation.dismiss()
        case .filterChanged: change { $0.replace(with: .preset(.cleared)) }
        case .filterChangedAndCleared:
            change { $0.replace(with: .preset(.cleared)) }
            change { $0.replace(with: .preset(.all)) }
        case .defaultChanged: state.setDefaultSpendingFilterID("active", budgetID: Self.budgetID)
        case .budgetReopened:
            store.closeOpenBudget()
            try #require(try await store.openCachedBudget(bundle.budget))
        }
        let before = model.filterSelection
        released.trip()
        await task.value
        // The reads these changes started, the sheet's included, must end before the store does.
        for read in reads { await read?.value }
        await model.loadLocal(budgetID: Self.budgetID, repository: state.transactionRepository)

        guard case .available(let rows) = try await SavedFilterSQL.fetchSavedTransactionFilters(
            in: try #require(store.database)
        ) else {
            Issue.record("Expected the saved filters")
            return
        }
        let isNew = write == .save || write == .saveAsDefault
        let written = try #require(rows.first { isNew ? $0.name == "New" : $0.id == "active" })
        #expect(rows.count == (isNew ? 2 : 1))
        #expect(written.filterConditions?.count == (isNew ? 1 : 2))

        if meanwhile.listFollows {
            #expect(model.filterSelection.savedFilterID == written.id)
            #expect(!model.filterSelection.isUnsaved(
                comparedWith: store.savedFilters.savedFilterLookup(id: written.id, budgetID: Self.budgetID)
            ))
        } else {
            #expect(model.filterSelection == before)
        }
        let isDefaultOfTheSave = write == .saveAsDefault && (meanwhile == .nothing || meanwhile == .sheetClosed)
        #expect(state.defaultSpendingFilterID(budgetID: Self.budgetID)
            == (meanwhile == .defaultChanged ? "active" : isDefaultOfTheSave ? written.id : nil))
    }
}
