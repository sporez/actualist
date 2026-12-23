import AppIntents
import Foundation
import Testing
@testable import Actualist

struct ShortcutMoneyTests {
    @Test func convertsMinorUnitsToIntentCurrencyAmount() {
        let amount = ShortcutMoney.intentAmount(minorUnits: 12_345)
        #expect(amount.amount == Decimal(string: "123.45"))
        #expect(amount.currencyCode == ShortcutMoney.currencyCode)
    }

    @Test func convertsNegativeMinorUnitsToIntentCurrencyAmount() {
        let amount = ShortcutMoney.intentAmount(minorUnits: -50)
        #expect(amount.amount == Decimal(string: "-0.50"))
    }

    @Test func convertsExactDecimalToMinorUnits() throws {
        #expect(try ShortcutMoney.minorUnits(from: Decimal(string: "12.50")!) == 1_250)
        #expect(try ShortcutMoney.minorUnits(from: Decimal(string: "12.5")!) == 1_250)
        #expect(try ShortcutMoney.minorUnits(from: Decimal(string: "-12.50")!) == -1_250)
        #expect(try ShortcutMoney.minorUnits(from: Decimal(0)) == 0)
    }

    @Test func roundsDecimalToNearestCent() throws {
        #expect(try ShortcutMoney.minorUnits(from: Decimal(string: "12.555")!) == 1_256)
        #expect(try ShortcutMoney.minorUnits(from: Decimal(string: "12.554")!) == 1_255)
        #expect(try ShortcutMoney.minorUnits(from: Decimal(string: "-12.555")!) == -1_256)
    }

    @Test func rejectsUnrepresentableOrOutOfRangeDecimals() throws {
        let limit = Money.maximumUserAmountMinorUnits
        let invalid: [Decimal] = [
            .nan, .greatestFiniteMagnitude, -.greatestFiniteMagnitude,
            Decimal(Int.max), Decimal(Int.max) / 100, -Decimal(Int.max) / 100,
            Decimal(limit + 1) / 100, -Decimal(limit + 1) / 100
        ]
        for amount in invalid {
            #expect(throws: ShortcutsError.amountInvalid) {
                _ = try ShortcutMoney.minorUnits(from: amount)
            }
        }
        #expect(try ShortcutMoney.minorUnits(from: Decimal(limit) / 100) == limit)
        #expect(try ShortcutMoney.minorUnits(from: -Decimal(limit) / 100) == -limit)
    }

    @Test func treatsAnUnaskedIntentAmountAsMissing() {
        let nan = IntentCurrencyAmount(amount: .nan, currencyCode: "USD")
        let zero = IntentCurrencyAmount(amount: 0, currencyCode: "USD")
        let real = IntentCurrencyAmount(amount: Decimal(string: "12.50")!, currencyCode: "USD")
        #expect(ShortcutMoney.isMissing(nan, zeroIsMissing: false))
        #expect(ShortcutMoney.isMissing(nan, zeroIsMissing: true))
        #expect(ShortcutMoney.isMissing(zero, zeroIsMissing: true))
        #expect(!ShortcutMoney.isMissing(zero, zeroIsMissing: false))
        #expect(!ShortcutMoney.isMissing(real, zeroIsMissing: true))
    }

    @Test(arguments: [
        ("ADP", "ADP", "USD", true),
        ("ADP", "ADP", "JPY", true),
        ("ADP", "USD", "EUR", false),
        ("EUR", "EUR", "USD", false),
        ("USD", "USD", "EUR", false),
        ("usd", "usd", "EUR", false),
        ("ADP", "EUR", "EUR", true),
        ("ADP", "GBP", "EUR", false),
        (nil, "ADP", "USD", false)
    ])
    func promptedCurrency(placeholder: String?, answer: String, budget: String, accepted: Bool) throws {
        let currency = BudgetCurrency.catalog(code: budget)
        let input = ShortcutMoney.Input(
            value: IntentCurrencyAmount(amount: 5, currencyCode: answer), placeholderCode: placeholder
        )
        let resolved = input.resolved(in: currency, localeCode: "USD")
        if accepted {
            #expect(resolved.currencyCode == budget)
            #expect(try ShortcutMoney.minorUnits(from: resolved, currency: currency) == 500)
        } else {
            #expect(throws: ShortcutsError.currencyMismatch) {
                try ShortcutMoney.minorUnits(from: resolved, currency: currency)
            }
        }
    }

    @Test func convertsIntentCurrencyAmountToMinorUnits() throws {
        let amount = IntentCurrencyAmount(
            amount: Decimal(string: "20.00")!,
            currencyCode: ShortcutMoney.currencyCode
        )
        #expect(try ShortcutMoney.minorUnits(from: amount) == 2_000)
    }

    @Test func rejectsMismatchedCurrencyCodes() {
        let amount = IntentCurrencyAmount(
            amount: Decimal(string: "20.00")!,
            currencyCode: ShortcutMoney.currencyCode == "EUR" ? "USD" : "EUR"
        )
        #expect(throws: ShortcutsError.currencyMismatch) {
            _ = try ShortcutMoney.minorUnits(from: amount)
        }
    }

    @Test func usesLocaleCurrencyCode() {
        #expect(!ShortcutMoney.currencyCode.isEmpty)
    }

    @Test(arguments: [("USD", 1_250), ("USD", 1_200), ("JPY", 1_250)])
    func spokenAmountsKeepStoredFractions(code: String, value: Int) {
        let hidden = BudgetCurrency.catalog(code: code, hideFraction: true)
        let exact = BudgetCurrency.catalog(code: code).showingStoredFraction(of: value)
        let expected = (value == 1_200 ? hidden : exact).formatted(value)
        #expect(ShortcutMoney.spoken(minorUnits: value, currency: hidden) == expected)
        #expect(ShortcutMoney.spoken(ShortcutMoney.intentAmount(minorUnits: value, currency: hidden), currency: hidden) == expected)
    }

    @Test func spokenAmountsUseFormattedMoney() {
        #expect(!ShortcutMoney.spoken(minorUnits: 1_250).isEmpty)
        #expect(!ShortcutMoney.spoken(nil).isEmpty)
        let amount = ShortcutMoney.intentAmount(minorUnits: 50)
        #expect(!ShortcutMoney.spoken(amount).isEmpty)
        let mismatched = IntentCurrencyAmount(amount: Decimal(1), currencyCode: "ZZZ")
        #expect(!ShortcutMoney.spoken(mismatched).isEmpty)
    }

    @Test func blankCurrencyCodeIsAcceptedAsLocaleCurrency() throws {
        let amount = IntentCurrencyAmount(amount: Decimal(string: "1.00")!, currencyCode: "")
        #expect(try ShortcutMoney.minorUnits(from: amount) == 100)
    }

    @Test func currencyNeutralBudgetAcceptsSameScaleIntentAmounts() throws {
        let amount = IntentCurrencyAmount(amount: Decimal(string: "1.00")!, currencyCode: "USD")
        #expect(try ShortcutMoney.minorUnits(from: amount, currency: BudgetCurrency.none) == 100)
    }

    @Test func currencyNeutralBudgetRejectsZeroDecimalIntentAmounts() {
        let amount = IntentCurrencyAmount(amount: Decimal(1_234), currencyCode: "JPY")
        #expect(throws: ShortcutsError.currencyMismatch) {
            _ = try ShortcutMoney.minorUnits(from: amount, currency: BudgetCurrency.none)
        }
    }
}
