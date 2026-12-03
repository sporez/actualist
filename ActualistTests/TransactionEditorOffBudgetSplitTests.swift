import Foundation
import Testing
@testable import Actualist

/// A split in an off-budget account keeps its split lines in the editor and on save. Actual clears
/// the lines' categories there, never the lines themselves.
@MainActor
struct TransactionEditorOffBudgetSplitTests {
    private static let accounts = [
        ActualAccount(id: "checking", name: "Checking", offbudget: false, closed: false),
        ActualAccount(id: "brokerage", name: "Brokerage", offbudget: true, closed: false),
    ]

    private static func child(
        _ id: String, account: String, amount: Int, payee: String, category: String?, notes: String?
    ) -> ActualTransaction {
        ActualTransaction(
            id: id,
            account: account,
            date: "2026-08-15",
            amount: amount,
            payee: payee,
            payeeName: nil,
            importedPayee: nil,
            category: category,
            notes: notes,
            cleared: .bool(false),
            isChild: true,
            parentID: "txn"
        )
    }

    private static func splitTransaction(account: String, categories: [String?]) -> ActualTransaction {
        ActualTransaction(
            id: "txn",
            account: account,
            date: "2026-08-15",
            amount: -10000,
            payee: nil,
            payeeName: nil,
            importedPayee: nil,
            category: nil,
            notes: "parent note",
            cleared: .bool(false),
            subtransactions: [
                child("kid-1", account: account, amount: -6000, payee: "cafe", category: categories[0], notes: "first"),
                child("kid-2", account: account, amount: -4000, payee: "market", category: categories[1], notes: "second"),
            ],
            isParent: true
        )
    }

    private static func editor(editing transaction: ActualTransaction) -> TransactionEditorViewModel {
        let model = TransactionEditorViewModel(editing: transaction)
        model.apply(
            TransactionEditorOptions(accounts: accounts, categories: [], categoryGroups: [], payees: []),
            loadedMonth: "2026-08"
        )
        return model
    }

    @Test func offBudgetSplitOpensAsSplitAndKeepsItsLinesWhenOnlyTheNoteChanges() async throws {
        let model = Self.editor(editing: Self.splitTransaction(account: "brokerage", categories: [nil, nil]))

        #expect(model.isSplit)
        #expect(model.splitRows.map(\.amountMinorUnits) == [-6000, -4000])

        model.notes = "changed"
        let repository = RecordingTransactionRepository()
        #expect(await model.submit(budgetID: "budget", repository: repository))

        let draft = try await repository.onlyUpdate().draft
        #expect(draft.isSplit)
        #expect(draft.isParent)
        #expect(draft.notes == "changed")
        #expect(draft.categoryID == nil)
        #expect(draft.splits.map(\.id) == ["kid-1", "kid-2"])
        #expect(draft.splits.map(\.amountMinorUnits) == [-6000, -4000])
        #expect(draft.splits.map(\.payeeID) == [.value("cafe"), .value("market")])
        #expect(draft.splits.map(\.notes) == [.value("first"), .value("second")])
        #expect(draft.splits.map(\.categoryID) == [nil, nil])
    }

    @Test func movingASplitToAnOffBudgetAccountKeepsItsLinesAndClearsTheirCategories() async throws {
        let model = Self.editor(editing: Self.splitTransaction(account: "checking", categories: ["food", "fun"]))
        #expect(model.splitRows.map(\.categoryID) == ["food", "fun"])

        model.selectAccount(Self.accounts[1])

        #expect(model.isSplit)
        #expect(model.splitRows.map(\.amountMinorUnits) == [-6000, -4000])
        #expect(model.splitRows.map(\.categoryID) == [nil, nil])

        let repository = RecordingTransactionRepository()
        #expect(await model.submit(budgetID: "budget", repository: repository))

        let draft = try await repository.onlyUpdate().draft
        #expect(draft.accountID == "brokerage")
        #expect(draft.isSplit)
        #expect(draft.splits.map(\.id) == ["kid-1", "kid-2"])
        #expect(draft.splits.map(\.amountMinorUnits) == [-6000, -4000])
        #expect(draft.splits.map(\.payeeID) == [.value("cafe"), .value("market")])
        #expect(draft.splits.map(\.notes) == [.value("first"), .value("second")])
        #expect(draft.splits.map(\.categoryID) == [nil, nil])
    }

    @Test func offBudgetSplitLinesTakeNoCategoryButStayEditable() {
        let model = Self.editor(editing: Self.splitTransaction(account: "brokerage", categories: [nil, nil]))
        let first = model.splitRows[0].id

        model.setSplitCategory(rowID: first, categoryID: "food", name: "Food")
        #expect(model.splitRows.map(\.categoryID) == [nil, nil])

        model.setSplitAmount(rowID: first, value: "7000")
        #expect(model.splitRows.map(\.amountMinorUnits) == [-7000, -4000])
    }
}
