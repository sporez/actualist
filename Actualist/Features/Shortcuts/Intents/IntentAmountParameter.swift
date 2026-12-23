import AppIntents

extension IntentParameter where Value == IntentCurrencyAmount {
    /// The parameter's amount, asking for it when Siri passed it empty
    /// (`ShortcutMoney.isMissing`).
    func valueAskingIfMissing(zeroIsMissing: Bool) async throws -> ShortcutMoney.Input {
        let original = wrappedValue
        guard ShortcutMoney.isMissing(original, zeroIsMissing: zeroIsMissing) else {
            return .init(value: original, placeholderCode: nil)
        }
        let answer = try await requestValue(IntentDialog("How much?"))
        return .init(value: answer, placeholderCode: original.currencyCode)
    }
}
