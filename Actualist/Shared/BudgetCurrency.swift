import Foundation
import SwiftUI

/// The open budget's currency: ISO code, displayed digits, and hide-fraction.
///
/// Actual 26.12 stores every amount as an integer with two implied decimals, whatever the
/// currency: ¥1,500 is 150000 (`IntegerAmount` in `loot-core/src/shared/util.ts`). The currency
/// decides only how many digits are shown (`displayDecimalPlaces`, 0 for IRR, JPY and KRW).
/// `storageScale` is the one conversion factor the display / parse / template / intent
/// boundaries use between a displayed amount and stored minor units.
struct BudgetCurrency: Hashable, Sendable {
    /// Implied decimals of every stored amount (`amountToInteger` / `integerToAmount` default).
    static let storageScale = 100

    var code: String
    /// Digits the currency shows: 0 for the zero-decimal currencies, otherwise 2.
    var displayDecimalPlaces: Int
    var hideFraction: Bool
    /// How typed amounts and budget headlines group and separate digits.
    var numberFormat: ActualNumberFormat = .commaDot

    static let none = BudgetCurrency(code: "", displayDecimalPlaces: 2, hideFraction: false)
    static let usd = BudgetCurrency(code: "USD", displayDecimalPlaces: 2, hideFraction: false)
    static let jpy = BudgetCurrency(code: "JPY", displayDecimalPlaces: 0, hideFraction: false)
    static let krw = BudgetCurrency(code: "KRW", displayDecimalPlaces: 0, hideFraction: false)

    /// Actual's bundled catalog uses the empty code for currency-neutral display.
    /// Known zero-decimal currencies show no decimals; unknown non-empty codes
    /// keep their ISO identifier and show 2 decimal places.
    static func catalog(
        code: String,
        hideFraction: Bool = false,
        numberFormat: ActualNumberFormat = .commaDot
    ) -> BudgetCurrency {
        let resolved = code
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .uppercased()
        let places = zeroDecimalCodes.contains(resolved) ? 0 : 2
        return BudgetCurrency(
            code: resolved,
            displayDecimalPlaces: places,
            hideFraction: hideFraction,
            numberFormat: numberFormat
        )
    }

    /// Wallet and Shortcut amounts may carry an ISO code even when the open
    /// budget is currency-neutral. Neutral budgets keep Actual's two-decimal
    /// scale and accept only same-scale codes; explicit codes still require
    /// an exact match.
    func accepts(_ otherCode: String) -> Bool {
        let incoming = otherCode
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .uppercased()
        guard !incoming.isEmpty else {
            return false
        }
        if code.isEmpty {
            return Self.catalog(code: incoming).displayDecimalPlaces == displayDecimalPlaces
        }
        return incoming == code.uppercased()
    }

    /// Stored minor units per unit typed into a digit-shifting field: Actual takes typed digits as
    /// "the currency's smallest unit (cents, whole yen)", so 1 for a two-decimal currency and 100
    /// for a zero-decimal one.
    var minorUnitsPerTypedDigit: Int {
        var scale = Self.storageScale
        for _ in 0..<min(displayDecimalPlaces, 2) { scale /= 10 }
        return scale
    }

    /// The currency an amount field shows `minorUnits` in: Actual's edit text shows a stored
    /// fraction of a whole unit unless fractions are hidden.
    func showingStoredFraction(of minorUnits: Int) -> BudgetCurrency {
        guard !hideFraction, minorUnits % Self.storageScale != 0 else { return self }
        var shown = self
        shown.displayDecimalPlaces = 2
        return shown
    }

    /// `minorUnits` rounded to the smallest unit the currency shows, for a gesture such as a
    /// slider that cannot ask for less: whole yen in a yen budget, unchanged elsewhere.
    func snappedToTypedUnit(_ minorUnits: Int) -> Int {
        let unit = UInt(minorUnitsPerTypedDigit)
        guard unit > 1 else { return minorUnits }
        let magnitude = Int(clamping: (minorUnits.magnitude + unit / 2) / unit * unit)
        return minorUnits < 0 ? -magnitude : magnitude
    }

    private var storageScaleDecimal: Decimal {
        Decimal(Self.storageScale)
    }

    /// Display units → integer minor units. `nil` for non-finite or unrepresentable values.
    func minorUnits(fromDisplay amount: Decimal) -> Int? {
        Self.storedAmount(fromDisplay: amount)
    }

    /// `minorUnits(fromDisplay:)` for a caller with no currency at hand: the stored form is the
    /// same for every one.
    static func storedAmount(fromDisplay amount: Decimal) -> Int? {
        guard amount.isFinite else {
            return nil
        }

        var scaled = amount * Decimal(storageScale)
        var rounded = Decimal()
        NSDecimalRound(&rounded, &scaled, 0, .plain)
        let number = NSDecimalNumber(decimal: rounded)
        let value = number.intValue
        guard NSDecimalNumber(value: value) == number else {
            return nil
        }
        return value
    }

    func minorUnits(fromDisplay amount: Double) -> Int? {
        guard amount.isFinite else {
            return nil
        }
        return minorUnits(fromDisplay: Decimal(amount))
    }

    func displayAmount(fromMinorUnits value: Int) -> Decimal {
        Decimal(value) / storageScaleDecimal
    }

    func displayUnits(fromMinorUnits value: Int) -> Double {
        NSDecimalNumber(decimal: displayAmount(fromMinorUnits: value)).doubleValue
    }

    var displayedFractionDigits: Int {
        hideFraction ? 0 : displayDecimalPlaces
    }

    func formatted(_ minorUnits: Int) -> String {
        Money(minorUnits: minorUnits).formatted(using: self)
    }

    /// Complications have room for whole units or one digit after a compact scale.
    func compactFormatted(_ minorUnits: Int) -> String {
        let units = displayAmount(fromMinorUnits: minorUnits)
        let places = units.magnitude < 1_000 ? 0 : 1
        let value = places == 0 ? units.rounded(to: 0) : units
        if code.isEmpty {
            return value.formatted(numberDisplayFormat.notation(.compactName).precision(.fractionLength(0...places)))
        }
        return value.formatted(
            currencyDisplayFormat.presentation(.narrow).notation(.compactName).precision(.fractionLength(0...places))
        )
    }

    /// The budget headline follows the synced number format. Round before
    /// formatting so an amount displayed as zero has no minus sign.
    func headlineFormatted(_ minorUnits: Int) -> String {
        let rounded = displayAmount(fromMinorUnits: minorUnits).rounded(to: displayedFractionDigits)
        var digits = rounded.magnitude.formatted(numberDisplayFormat.locale(numberFormat.displayLocale))
        if numberFormat == .apostropheDot {
            digits = digits.replacingOccurrences(of: "'", with: String(numberFormat.thousandsSeparator))
        }
        guard !code.isEmpty else { return rounded < 0 ? "-" + digits : digits }

        // Keep the native currency symbol, sign and placement around the formatted digits.
        let native = rounded.formatted(currencyDisplayFormat.attributed)
        guard let first = native.runs.first(where: { $0.numberPart != nil }),
              let last = native.runs.last(where: { $0.numberPart != nil }) else {
            return String(native.characters)
        }
        return String(native.characters[..<first.range.lowerBound])
            + digits
            + String(native.characters[last.range.upperBound...])
    }

    /// A change amount: `+` before an increase, the formatter's minus before a
    /// decrease, and no sign on zero.
    func signedFormatted(_ minorUnits: Int) -> String {
        minorUnits > 0 ? "+\(formatted(minorUnits))" : formatted(minorUnits)
    }

    /// Actual's `forEdit`: the currency's digits, two when the stored amount has a fraction of a
    /// whole unit (`value % 100 != 0`), none with Hide decimal places.
    func editableAmountText(fromMinorUnits value: Int) -> String {
        let digits = hideFraction
            ? 0
            : (value % Self.storageScale != 0 ? 2 : displayDecimalPlaces)
        let style = Decimal.FormatStyle
            .number
            .precision(.fractionLength(digits...digits))
            .rounded(rule: .toNearestOrAwayFromZero)
            .locale(Locale(identifier: "en_US_POSIX"))
        return displayAmount(fromMinorUnits: value).formatted(style)
    }

    /// Whole-currency rounding used by template `removeFraction`.
    /// USD `12345` → `12300`; JPY `150050` → `150100`.
    func removingFraction(fromMinorUnits value: Int) -> Int {
        minorUnits(fromDisplay: displayAmount(fromMinorUnits: value).rounded(to: 0)) ?? value
    }
}

extension Money {
    func decimalValue(using currency: BudgetCurrency) -> Decimal {
        currency.displayAmount(fromMinorUnits: minorUnits)
    }

    func formatted(using currency: BudgetCurrency) -> String {
        let amount = decimalValue(using: currency)
        if currency.code.isEmpty {
            return amount.formatted(currency.numberDisplayFormat)
        }
        return amount.formatted(currency.currencyDisplayFormat)
    }
}

private extension BudgetCurrency {
    static let zeroDecimalCodes: Set<String> = ["IRR", "JPY", "KRW"]

    var numberDisplayFormat: Decimal.FormatStyle {
        .number
            .precision(.fractionLength(displayedFractionDigits...displayedFractionDigits))
            .rounded(rule: .toNearestOrAwayFromZero)
    }

    var currencyDisplayFormat: Decimal.FormatStyle.Currency {
        .init(code: code)
            .precision(.fractionLength(displayedFractionDigits...displayedFractionDigits))
            .rounded(rule: .toNearestOrAwayFromZero)
    }
}

private extension Decimal {
    func rounded(to scale: Int) -> Decimal {
        var value = self
        var result = Decimal()
        NSDecimalRound(&result, &value, scale, .plain)
        return result
    }
}

private enum BudgetCurrencyEnvironmentKey: EnvironmentKey {
    static let defaultValue = BudgetCurrency.usd
}

extension EnvironmentValues {
    var budgetCurrency: BudgetCurrency {
        get { self[BudgetCurrencyEnvironmentKey.self] }
        set { self[BudgetCurrencyEnvironmentKey.self] = newValue }
    }
}
