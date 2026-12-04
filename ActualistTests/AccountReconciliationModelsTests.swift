import Foundation
import Testing
@testable import Actualist

struct AccountReconciliationModelsTests {
    @Test func calculationPreservesSignedDifferenceAndEligibility() {
        let positive = AccountReconciliationCalculation(targetBalance: 15_000, clearedBalance: 12_500)
        let negative = AccountReconciliationCalculation(targetBalance: -20_000, clearedBalance: -17_000)
        let zero = AccountReconciliationCalculation(targetBalance: 4_200, clearedBalance: 4_200)

        #expect(positive.difference == 2_500)
        #expect(positive.canCreateAdjustment)
        #expect(!positive.canLockTransactions)
        #expect(negative.difference == -3_000)
        #expect(negative.canCreateAdjustment)
        #expect(zero.isBalanced)
        #expect(zero.canLockTransactions)
        #expect(!zero.canCreateAdjustment)
    }

    @Test func calculationFailsClosedOnIntegerOverflow() {
        let calculation = AccountReconciliationCalculation(
            targetBalance: .max,
            clearedBalance: -1
        )

        #expect(calculation.difference == nil)
        #expect(!calculation.isBalanced)
        #expect(!calculation.canCreateAdjustment)
        #expect(!calculation.canLockTransactions)
    }

    @Test func inputParsesSignedAmountsAtTwoImpliedDecimals() {
        #expect(AccountReconciliationAmountInput(text: "+123.45").minorUnits(currency: .usd) == .success(12_345))
        #expect(AccountReconciliationAmountInput(text: "-123").minorUnits(currency: .jpy) == .success(-12_300))
    }

    @Test func inputReadsTypedBalancesLikeActual() {
        let cases: [(String, Int)] = [
            ("1.005", 100), (".50", 50), ("10+5", 1_500), ("(12.34)", 1_234), ("12a", 1_200), ("1,234.56", 123_456)
        ]
        for (text, expected) in cases {
            #expect(AccountReconciliationAmountInput(text: text).minorUnits(currency: .usd) == .success(expected), "\(text)")
        }
        #expect(AccountReconciliationAmountInput(text: "1.5").minorUnits(currency: .jpy) == .success(150))
    }

    @Test func inputFollowsTheBudgetsNumberFormatNotTheDeviceLocale() {
        let german = BudgetCurrency.catalog(code: "EUR", numberFormat: .dotComma)
        #expect(AccountReconciliationAmountInput(text: "1.234,56").minorUnits(currency: german) == .success(123_456))
        #expect(AccountReconciliationAmountInput(text: "12,345").minorUnits(currency: german) == .success(1_235))
        let french = BudgetCurrency.catalog(code: "EUR", numberFormat: .spaceComma)
        #expect(AccountReconciliationAmountInput(text: "1 234,56").minorUnits(currency: french) == .success(123_456))
        #expect(AccountReconciliationAmountInput(text: "1\u{202F}234,56").minorUnits(currency: french) == .success(123_456))
        #expect(AccountReconciliationAmountInput(text: "1,234.56").minorUnits(currency: .usd) == .success(123_456))
    }

    @Test func inputRejectsEmptyJunkAndOverflow() {
        #expect(AccountReconciliationAmountInput().minorUnits(currency: .usd) == .failure(.empty))
        #expect(AccountReconciliationAmountInput(text: "  ").minorUnits(currency: .usd) == .failure(.empty))
        #expect(AccountReconciliationAmountInput(text: "--1").minorUnits(currency: .usd) == .failure(.invalid))
        #expect(AccountReconciliationAmountInput(text: "abc").minorUnits(currency: .usd) == .failure(.invalid))
        #expect(
            AccountReconciliationAmountInput(text: "999999999999999999999999999999")
                .minorUnits(currency: .usd) == .failure(.outOfRange)
        )
    }

    @Test func inputFormatsAnExistingMinorUnitTarget() {
        let input = AccountReconciliationAmountInput(minorUnits: -12_345, currency: .usd)
        #expect(input.text == "-123.45")
        #expect(input.isNegative)
        #expect(input.magnitudeText == "123.45")
    }

    @Test func inputSignTogglePreservesMagnitude() {
        var input = AccountReconciliationAmountInput(minorUnits: 2_500, currency: .usd)
        #expect(!input.isNegative)
        #expect(input.magnitudeText == "25.00")

        input.toggleSign()
        #expect(input.text == "-25.00")
        input.setMagnitudeText("12.34")
        #expect(input.text == "-12.34")
        #expect(
            input.minorUnits(currency: .usd) == .success(-1_234)
        )
        input.toggleSign()
        #expect(input.text == "12.34")
        #expect(
            input.minorUnits(currency: .usd) == .success(1_234)
        )
    }

    @Test func snapshotConvertsMillisecondsToDate() throws {
        let snapshot = AccountReconciliationSnapshot(
            accountID: "checking",
            accountName: "Checking",
            workingBalance: 0,
            clearedBalance: 0,
            lastSyncedBalance: nil,
            lastReconciledMilliseconds: 1_700_000_000_500,
            capability: .available
        )
        let date = try #require(snapshot.lastReconciledAt)
        #expect(date.timeIntervalSince1970 == 1_700_000_000.5)
    }

    @Test func entryCopyMatchesActualPWAConcepts() {
        #expect(AccountReconciliationCopy.balancePrompt
            == "Enter the balance your bank shows right now.")
        #expect(AccountReconciliationCopy.lastBankBalance == "Last Balance from Bank")
        #expect(AccountReconciliationCopy.useBankBalance == "Use bank balance")
        #expect(AccountReconciliationCopy.reconcile == "Reconcile")
    }
}
