import AppIntents
import Foundation

enum ShortcutMoney {
    struct Input: Sendable {
        let value: IntentCurrencyAmount
        let placeholderCode: String?

        /// Shortcuts preselects the first currency in its list and returns it even
        /// for a bare number. Preserve the device currency and any changed code.
        func resolved(in currency: BudgetCurrency, localeCode: String = ShortcutMoney.currencyCode) -> IntentCurrencyAmount {
            guard let placeholderCode, value.currencyCode == placeholderCode else { return value }
            let code = BudgetCurrency.catalog(code: placeholderCode).code
            guard code == Locale.Currency.isoCurrencies.first?.identifier,
                  code != localeCode, code != currency.code else { return value }
            return IntentCurrencyAmount(amount: value.amount, currencyCode: currency.code)
        }
    }

    static var fallback: BudgetCurrency {
        BudgetCurrency.catalog(code: Locale.current.currency?.identifier ?? "USD")
    }

    static var currencyCode: String {
        fallback.code
    }

    static func intentAmount(
        minorUnits: Int,
        currency: BudgetCurrency? = nil
    ) -> IntentCurrencyAmount {
        let resolved = currency ?? fallback
        return IntentCurrencyAmount(
            amount: resolved.displayAmount(fromMinorUnits: minorUnits),
            currencyCode: resolved.code
        )
    }

    static func minorUnits(
        from decimal: Decimal,
        currency: BudgetCurrency? = nil
    ) throws -> Int {
        let resolved = currency ?? fallback
        // Invariant: every Shortcut amount converts here, so this is the one place that keeps
        // it inside the money input's limit. The display-unit check runs first so the
        // conversion never sees a value near Int64's edge, where it rounds through Double.
        let limit = Money.maximumUserAmountMinorUnits
        guard decimal.isFinite, decimal.magnitude <= Decimal(limit),
              let value = resolved.minorUnits(fromDisplay: decimal),
              (-limit...limit).contains(value)
        else {
            throw ShortcutsError.amountInvalid
        }
        return value
    }

    static func minorUnits(
        from amount: IntentCurrencyAmount,
        currency: BudgetCurrency? = nil
    ) throws -> Int {
        let resolved = currency ?? fallback
        let code = amount.currencyCode.trimmingCharacters(in: .whitespacesAndNewlines)
        if !code.isEmpty, !resolved.accepts(code) {
            throw ShortcutsError.currencyMismatch
        }
        return try minorUnits(from: amount.amount, currency: resolved)
    }

    /// Siri on iOS 27.1 passes a required amount it never asked for as 0 (or
    /// a non-finite value) instead of prompting. Such an amount must be asked
    /// for, not rejected. Where 0 is a real value (a category budget), only a
    /// non-finite amount counts as missing.
    static func isMissing(_ amount: IntentCurrencyAmount, zeroIsMissing: Bool) -> Bool {
        !amount.amount.isFinite || (zeroIsMissing && amount.amount.isZero)
    }

    static func spoken(
        _ amount: IntentCurrencyAmount?,
        currency: BudgetCurrency? = nil
    ) -> String {
        let resolved = currency ?? amount.map { BudgetCurrency.catalog(code: $0.currencyCode) } ?? fallback
        guard let amount else {
            return resolved.formatted(0)
        }
        return spoken(minorUnits: (try? minorUnits(from: amount, currency: resolved)) ?? 0, currency: resolved)
    }

    static func spoken(minorUnits: Int, currency: BudgetCurrency? = nil) -> String {
        var resolved = currency ?? fallback
        if minorUnits % BudgetCurrency.storageScale != 0 { resolved.hideFraction = false }
        return resolved.showingStoredFraction(of: minorUnits).formatted(minorUnits)
    }
}
