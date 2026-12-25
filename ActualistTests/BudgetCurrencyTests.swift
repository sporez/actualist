import Foundation
import Testing
@testable import Actualist

struct BudgetCurrencyTests {
    // The budget text oracle has no compact complication format.
    @Test(arguments: [
        (BudgetCurrency.usd, 243_120, "$2.4K"), (.usd, -3_750, "-$38"), (.usd, -10, "$0"),
        (.jpy, 15_000_000, "¥150K"), (.none, 243_120, "2.4K"), (.none, 100_000, "1K")
    ])
    func compactTextUsesStoredUnits(currency: BudgetCurrency, value: Int, expected: String) {
        #expect(currency.compactFormatted(value) == expected)
    }

    @Test func catalogPreservesEmptyCodesAsCurrencyNeutral() {
        #expect(BudgetCurrency.catalog(code: "") == .none)
        #expect(BudgetCurrency.catalog(code: "  ") == .none)
        #expect(BudgetCurrency.catalog(code: "usd").code == "USD")
        #expect(BudgetCurrency.catalog(code: "usd").displayDecimalPlaces == 2)
    }

    @Test func catalogUsesZeroDecimalsForYenAndWon() {
        #expect(BudgetCurrency.catalog(code: "JPY") == .jpy)
        #expect(BudgetCurrency.catalog(code: "krw") == .krw)
        #expect(BudgetCurrency.catalog(code: "GBP").displayDecimalPlaces == 2)
        #expect(BudgetCurrency.catalog(code: "GBP").code == "GBP")
    }

    @Test func catalogKeepsUnknownCodesAtTwoDecimals() {
        let currency = BudgetCurrency.catalog(code: "XXX")
        #expect(currency.code == "XXX")
        #expect(currency.displayDecimalPlaces == 2)
    }

    @Test func catalogPreservesHideFraction() {
        #expect(BudgetCurrency.catalog(code: "USD", hideFraction: true).hideFraction)
        #expect(!BudgetCurrency.catalog(code: "JPY", hideFraction: false).hideFraction)
    }

    @Test func neutralCurrencyAcceptsSameScaleCodesOnly() {
        #expect(BudgetCurrency.none.accepts("USD"))
        #expect(BudgetCurrency.none.accepts("cad"))
        #expect(BudgetCurrency.none.accepts("GBP"))
        #expect(!BudgetCurrency.none.accepts("JPY"))
        #expect(!BudgetCurrency.none.accepts("KRW"))
        #expect(!BudgetCurrency.none.accepts(""))
        #expect(!BudgetCurrency.none.accepts("  "))
        #expect(BudgetCurrency.usd.accepts("usd"))
        #expect(!BudgetCurrency.usd.accepts("CAD"))
        #expect(!BudgetCurrency.usd.accepts("JPY"))
        #expect(!BudgetCurrency.jpy.accepts("USD"))
        #expect(BudgetCurrency.jpy.accepts("jpy"))
    }

    @Test func convertsTwoDecimalDisplayAmounts() {
        #expect(BudgetCurrency.usd.minorUnits(fromDisplay: Decimal(string: "12.34")!) == 1_234)
        #expect(BudgetCurrency.usd.minorUnits(fromDisplay: Decimal(string: "-12.34")!) == -1_234)
        #expect(BudgetCurrency.usd.minorUnits(fromDisplay: Decimal(string: "12.3")!) == 1_230)
        #expect(BudgetCurrency.usd.displayAmount(fromMinorUnits: 1_234) == Decimal(string: "12.34"))
        #expect(BudgetCurrency.usd.displayAmount(fromMinorUnits: -50) == Decimal(string: "-0.5"))
    }

    /// Actual 26.12 stores every currency with two implied decimals: ¥1,500 is 150000.
    @Test func convertsZeroDecimalDisplayAmountsAtTwoImpliedDecimals() {
        #expect(BudgetCurrency.jpy.minorUnits(fromDisplay: Decimal(1_234)) == 123_400)
        #expect(BudgetCurrency.jpy.minorUnits(fromDisplay: Decimal(string: "1234.4")!) == 123_440)
        #expect(BudgetCurrency.jpy.minorUnits(fromDisplay: Decimal(string: "1234.5")!) == 123_450)
        #expect(BudgetCurrency.krw.minorUnits(fromDisplay: Decimal(string: "-1500")!) == -150_000)
        #expect(BudgetCurrency.jpy.displayAmount(fromMinorUnits: 123_400) == Decimal(1_234))
        #expect(BudgetCurrency.jpy.displayAmount(fromMinorUnits: 150_050) == Decimal(string: "1500.5"))
    }

    @Test func storageScaleIsTwoImpliedDecimalsForEveryCurrency() {
        for currency in [BudgetCurrency.none, .usd, .jpy, .krw, .catalog(code: "IRR"), .catalog(code: "EUR")] {
            #expect(currency.minorUnits(fromDisplay: Decimal(7)) == 700)
        }
    }

    @Test func roundsHalfAwayFromZero() {
        #expect(BudgetCurrency.usd.minorUnits(fromDisplay: Decimal(string: "12.345")!) == 1_235)
        #expect(BudgetCurrency.usd.minorUnits(fromDisplay: Decimal(string: "12.344")!) == 1_234)
        #expect(BudgetCurrency.usd.minorUnits(fromDisplay: Decimal(string: "-12.345")!) == -1_235)
    }

    @Test func rejectsNonFiniteAndUnrepresentableAmounts() {
        #expect(BudgetCurrency.usd.minorUnits(fromDisplay: Decimal.nan) == nil)
        #expect(BudgetCurrency.usd.minorUnits(fromDisplay: Decimal.greatestFiniteMagnitude) == nil)
        #expect(BudgetCurrency.usd.minorUnits(fromDisplay: Double.nan) == nil)
        #expect(BudgetCurrency.usd.minorUnits(fromDisplay: Double.infinity) == nil)
    }

    @Test func removeFractionRoundsToWholeCurrencyUnits() {
        #expect(BudgetCurrency.usd.removingFraction(fromMinorUnits: 12_345) == 12_300)
        #expect(BudgetCurrency.usd.removingFraction(fromMinorUnits: 12_350) == 12_400)
        #expect(BudgetCurrency.usd.removingFraction(fromMinorUnits: -12_350) == -12_400)
        // Actual's removeFraction is `amountToInteger(Math.round(integerToAmount(n)))` at two decimals.
        #expect(BudgetCurrency.jpy.removingFraction(fromMinorUnits: 123_400) == 123_400)
        #expect(BudgetCurrency.jpy.removingFraction(fromMinorUnits: 150_050) == 150_100)
        #expect(BudgetCurrency.jpy.removingFraction(fromMinorUnits: 150_049) == 150_000)
    }

    @Test func moneyOverloadsUseBudgetScaleAndCode() {
        #expect(Money(minorUnits: 1_234).decimalValue(using: .usd) == Decimal(string: "12.34"))
        #expect(Money(minorUnits: 123_400).decimalValue(using: .jpy) == Decimal(1_234))

        let neutral = Money(minorUnits: 1_234).formatted(using: .none)
        #expect(!neutral.contains("$"))
        #expect(!neutral.localizedCaseInsensitiveContains("USD"))

        let yen = Money(minorUnits: 123_400).formatted(using: .jpy)
        #expect(!yen.contains("."))
        #expect(yen.contains("1,234") || yen.contains("1234"))

        let pounds = Money(minorUnits: 1_234).formatted(using: BudgetCurrency.catalog(code: "GBP"))
        #expect(!pounds.contains("$"))
        #expect(pounds.contains("12.34"))
    }

    /// A stored fraction of a yen shows rounded to whole yen, half away from zero, as
    /// `Intl.NumberFormat` does for Actual (150050 reads ¥1,501), not half to even.
    @Test func zeroDecimalDisplayRoundsAStoredFractionHalfAwayFromZero() {
        #expect(Money(minorUnits: 150_050).formatted(using: .jpy).contains("1,501"))
        #expect(Money(minorUnits: 150_150).formatted(using: .jpy).contains("1,502"))
        #expect(Money(minorUnits: -150_050).formatted(using: .jpy).contains("1,501"))
        #expect(Money(minorUnits: 150_049).formatted(using: .jpy).contains("1,500"))
    }

    /// Actual's `forEdit` shows two digits for a stored fraction and the currency's digits otherwise.
    @Test func editableTextShowsAStoredFractionOfAYen() {
        #expect(BudgetCurrency.jpy.editableAmountText(fromMinorUnits: 150_000) == "1500")
        #expect(BudgetCurrency.jpy.editableAmountText(fromMinorUnits: 150_050) == "1500.50")
        #expect(BudgetCurrency.usd.editableAmountText(fromMinorUnits: 150_050) == "1500.50")
        #expect(BudgetCurrency.usd.editableAmountText(fromMinorUnits: 150_000) == "1500.00")
    }

    /// Digits typed into a digit-shifting field are the currency's smallest displayed unit.
    @MainActor @Test func typedDigitsAreInTheSmallestDisplayedUnit() throws {
        #expect(BudgetCurrency.usd.minorUnitsPerTypedDigit == 1)
        #expect(BudgetCurrency.none.minorUnitsPerTypedDigit == 1)
        #expect(BudgetCurrency.jpy.minorUnitsPerTypedDigit == 100)
        #expect(BudgetCurrency.krw.minorUnitsPerTypedDigit == 100)

        let workflow = BudgetAssignmentWorkflow()
        let category = try BudgetViewModelFixtures.decodeCategory(budgeted: 0)
        workflow.begin(for: category, budgetID: "budget", month: "2026-07", currency: .jpy)
        for digit in [1, 5, 0, 0] { workflow.appendDigit(digit) }
        #expect(workflow.draft?.inputAmount == 150_000)
        #expect(workflow.draft?.finalBudgeted == 150_000)
    }
}
