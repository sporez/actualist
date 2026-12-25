import Foundation

struct Money: Hashable, Sendable {
    var minorUnits: Int

    init(minorUnits: Int) {
        self.minorUnits = minorUnits
    }
}

extension Int {
    var actualMoney: Money {
        Money(minorUnits: self)
    }
}

extension Money {
    /// Largest absolute amount (Actual minor units) a user gesture or a write
    /// restoring one may create. Shared by the move-money workflow and the
    /// History undo conflict check.
    /// Clamped so the file also compiles where `Int` is 32 bits (Apple Watch Series 8 and older).
    static let maximumUserAmountMinorUnits = Int(clamping: 9_000_000_000_000_000 as Int64)
}
