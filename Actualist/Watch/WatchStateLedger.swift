import Foundation

/// Numbers the states the phone sends and remembers an erase the watch was not told about.
@MainActor
struct WatchStateLedger {
    let defaults: UserDefaults
    private static let issuerKey = "actualist.watchState.issuer"
    private static let numberKey = "actualist.watchState.number"
    private static let owesClearKey = "actualist.watchState.owesClear"

    func next() -> WatchStateOrder {
        // A reinstalled app starts again at 1, so its numbers need a name of their own.
        let issuer = defaults.string(forKey: Self.issuerKey).flatMap(UUID.init(uuidString:)) ?? UUID()
        let number = defaults.integer(forKey: Self.numberKey) + 1
        defaults.set(issuer.uuidString, forKey: Self.issuerKey)
        defaults.set(number, forKey: Self.numberKey)
        return WatchStateOrder(issuer: issuer, number: number)
    }

    /// True from an erase until a state that replaces the old numbers was handed over.
    var owesClear: Bool {
        get { defaults.bool(forKey: Self.owesClearKey) }
        nonmutating set { defaults.set(newValue, forKey: Self.owesClearKey) }
    }
}
