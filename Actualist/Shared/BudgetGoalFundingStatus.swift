import Foundation

/// How Actual colors a budget row's balance: desktop-client
/// `makeBalanceAmountStyle`, with the arguments `BalanceWithCarryover` passes it.
/// Below zero is negative whatever the goal. Without a stored goal, zero is
/// zero and anything else positive. With one, the compared amount is funded at
/// or above the goal and underfunded below it, a zero balance included. Every
/// amount is first rounded to the precision Actual displays. Actualist does not
/// gate this on Actual's goal templates feature flag: a stored goal exists only
/// because templates were applied.
enum BudgetGoalFundingStatus {
    enum State: Equatable, Sendable {
        case negative
        case zero
        case noGoalPositive
        case funded
        case underfunded

        /// The Budget pill's tone, also used by the widgets: a met goal and a
        /// positive amount without a goal are both `positive`.
        var tone: AmountTone {
            switch self {
            case .negative: .negative
            case .zero: .zero
            case .noGoalPositive, .funded: .positive
            case .underfunded: .caution
            }
        }
    }

    /// `displayed` is the amount the row shows: the balance, or what a tracking
    /// income category received. A long goal is compared with it; any other
    /// goal with this month's `budgeted` amount.
    static func state(
        displayed: Int,
        budgeted: Int,
        goal: BudgetCategoryGoal?,
        currency: BudgetCurrency
    ) -> State {
        let wholeUnits = currency.hideFraction || currency.displayDecimalPlaces == 0
        let shown = displayedPrecision(displayed, wholeUnits: wholeUnits)
        if shown < 0 {
            return .negative
        }
        guard let goal else {
            return shown == 0 ? .zero : .noGoalPositive
        }
        let compared = goal.isLongGoal ? shown : displayedPrecision(budgeted, wholeUnits: wholeUnits)
        return compared < displayedPrecision(goal.amount, wholeUnits: wholeUnits) ? .underfunded : .funded
    }

    /// Actual's `currencyToAmount(integerToCurrency(value))`: the value divided
    /// by 100 whatever the currency, rounded half away from zero to two decimals,
    /// or to a whole number with Hide decimal places or in a currency without
    /// decimals, and "-0" read as 0. In
    /// hundredths, or in whole units. A whole number of minor units divided by
    /// 100 is never off by a rounding step, halves included, so integer
    /// arithmetic gives the same result.
    private static func displayedPrecision(_ minorUnits: Int, wholeUnits: Bool) -> Int {
        guard wholeUnits else {
            return minorUnits
        }
        let units = Int((minorUnits.magnitude + 50) / 100)
        return minorUnits < 0 ? -units : units
    }
}
