import Foundation
import Testing
@testable import Actualist

/// Number pads that shift digits take them as the currency's smallest displayed unit, like
/// Actual's mobile amount field: whole yen in a yen budget, cents elsewhere. Stored amounts have
/// two implied decimals either way.
@MainActor
struct DigitAmountEntryTests {
    @Test func transactionEditorTakesTypedDigitsAsWholeYen() {
        let model = TransactionEditorViewModel()
        model.currency = .jpy
        model.setAmountInput("1500")
        #expect(model.amountCents == 150_000)

        model.currency = .usd
        model.setAmountInput("15000")
        #expect(model.amountCents == 15_000)
    }

    @Test func splitLineTakesTypedDigitsAsWholeYen() throws {
        let model = TransactionEditorViewModel()
        model.currency = .jpy
        model.setAmountInput("1500")
        model.beginSplit()
        let rowID = try #require(model.splitRows.first?.id)
        model.setSplitAmount(rowID: rowID, value: "900")
        #expect(model.splitRows.first?.amountMinorUnits == -90_000)
        #expect(model.splitAmountDigits(rowID: rowID) == "900")
    }

    @Test func moveMoneyKeypadTakesTypedDigitsAsWholeYen() throws {
        let model = BudgetViewModel(initialBudgetID: "budget")
        model.currency = .jpy
        model.selectedMonth = "2026-06"
        model.budgetMonth = try BudgetViewModelFixtures.decodeBudgetMonth(
            visibleCategoryBalance: 1_000_000,
            hiddenCategoryBalance: 0,
            counterpartyCategoryBalance: 100_000,
            lastMonthOverspent: 0
        )
        let category = try #require(model.budgetMonth?.categoryGroups.first(where: { !$0.isIncome })?.visibleCategories.first)
        model.beginAssignmentEditing(for: category)
        model.beginMoveMoney()
        model.toggleMoveMoneyDestination(.category(id: "utilities", name: "Utilities"))
        model.setFocusedMoveMoneyAllocation("utilities")
        for digit in [1, 5, 0, 0] { model.appendMoveMoneyDigit(digit) }
        #expect(model.moveMoneyDraft?.allocations.first(where: { $0.id == "utilities" })?.amount == 150_000)
        model.deleteMoveMoneyDigit()
        #expect(model.moveMoneyDraft?.allocations.first(where: { $0.id == "utilities" })?.amount == 15_000)
    }
}
