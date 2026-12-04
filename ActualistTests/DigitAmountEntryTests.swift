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

    /// Actual's edit text shows a stored fraction of a yen, so the amount field does too, and its
    /// digits are that text's: whole yen once Hide decimal places rounds the fraction away.
    @Test func aStoredFractionOfAYenIsShownWhereItCanBeEdited() {
        let model = TransactionEditorViewModel()
        model.currency = .jpy
        model.amountDigits = "150050"
        #expect(model.formattedAmount.contains("1,500.50"))
        #expect(model.amountFieldDigits == "150050")

        model.currency = .catalog(code: "JPY", hideFraction: true)
        #expect(model.formattedAmount.contains("1,501"))
        #expect(model.amountFieldDigits == "1501")
        model.setAmountInput("1501")
        #expect(model.amountCents == 150_050)
        model.setAmountInput("15015")
        #expect(model.amountCents == 1_501_500)
    }

    /// With Hide decimal places edit text rounds half away from zero, like the shown amount.
    @Test func hiddenFractionEditTextRoundsLikeTheShownAmount() {
        let hidden = BudgetCurrency.catalog(code: "USD", hideFraction: true)
        #expect(hidden.editableAmountText(fromMinorUnits: 250) == "3")
        #expect(hidden.formatted(250).contains("3"))
    }

    /// With nothing available the slider still spans a useful range in yen.
    @Test func moveMoneySliderFloorIsAThousandYen() {
        #expect(BudgetMoveMoneySliderMetrics.maximumAmount(baselineAmount: 0, currentAmount: 0, currency: .jpy) == 100_000)
        #expect(BudgetMoveMoneySliderMetrics.maximumAmount(baselineAmount: 0, currentAmount: 0) == 1_000)
    }

    /// A slider reads stored amounts as yen and cannot ask for a fraction of one.
    @Test func moveMoneySliderStaysInWholeYen() throws {
        let spec = BudgetMoveMoneySliderSpec(amount: 150_000, detentAmount: 0, maximumAmount: 300_000, currency: .jpy)
        #expect(spec.amountDollars == 1_500)
        #expect(spec.maximumDollars == 3_000)

        let workflow = BudgetMoveMoneyWorkflow()
        let category = try BudgetViewModelFixtures.decodeCategory(budgeted: 0)
        workflow.begin(for: category, budgetID: "budget", month: "2026-06")
        workflow.selectDestination(.toBudget)
        workflow.setAmountDollars(1_234.567, currency: .jpy)
        #expect(workflow.draft?.amount == 123_500)
        workflow.setAmountDollars(12.345, currency: .usd)
        #expect(workflow.draft?.amount == 1_235)

        let step = BudgetMoveMoneyCoverIntro.amount(progress: 0.333, target: 150_000, currency: .jpy)
        #expect(step == 50_000)
        #expect(BudgetMoveMoneyCoverIntro.amount(progress: 1, target: 150_050, currency: .jpy) == 150_050)
    }
}
