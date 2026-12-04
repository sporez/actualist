import Testing
@testable import Actualist

/// The edges of Actual's balance coloring that the Budget pill relies on. The
/// oracle replay (`BudgetGoalStatusOracleReplayTests`) compares every recorded
/// case with Actual; these name the ones the plan calls out.
struct BudgetGoalFundingStatusTests {
    private typealias State = BudgetGoalFundingStatus.State
    private static let usd = BudgetCurrency.usd
    private static let wholeUnits = BudgetCurrency(code: "USD", displayDecimalPlaces: 2, hideFraction: true)

    /// A yen goal compares like any other: amounts have two implied decimals.
    @Test func yenGoalComparesAtTwoImpliedDecimals() {
        let hidden = BudgetCurrency(code: "JPY", displayDecimalPlaces: 0, hideFraction: true)
        #expect(state(150_000, budgeted: 150_000, goal: 150_000, currency: .jpy) == .funded)
        #expect(state(140_000, budgeted: 140_000, goal: 150_000, currency: .jpy) == .underfunded)
        // With Hide decimal places a fraction of a yen below the goal rounds up to it.
        #expect(state(149_950, budgeted: 149_950, goal: 150_000, currency: hidden) == .funded)
    }

    private func state(
        _ displayed: Int, budgeted: Int = 0, goal: Int? = nil, longGoal: Bool = false,
        currency: BudgetCurrency = usd
    ) -> State {
        BudgetGoalFundingStatus.state(
            displayed: displayed,
            budgeted: budgeted,
            goal: goal.map { BudgetCategoryGoal(amount: $0, isLongGoal: longGoal) },
            currency: currency
        )
    }

    @Test func withoutAGoalTheSignDecides() {
        #expect(state(-1) == .negative)
        #expect(state(0) == .zero)
        #expect(state(1) == .noGoalPositive)
    }

    @Test func belowZeroIsNegativeWhateverTheGoal() {
        #expect(state(-500, budgeted: 1_000, goal: 1_000) == .negative)
        #expect(state(-100, goal: 150_000, longGoal: true) == .negative)
    }

    @Test func aTemplateGoalComparesThisMonthsBudget() {
        #expect(state(2_000, budgeted: 3_000, goal: 5_000) == .underfunded)
        #expect(state(2_000, budgeted: 5_000, goal: 5_000) == .funded)
        #expect(state(2_000, budgeted: 6_000, goal: 5_000) == .funded)
        // A carried-in balance covering the goal does not count.
        #expect(state(9_000, budgeted: 1_000, goal: 5_000) == .underfunded)
    }

    @Test func aMetGoalAtAZeroBalanceIsFunded() {
        #expect(state(0, budgeted: 5_000, goal: 5_000) == .funded)
        #expect(state(0, budgeted: 3_000, goal: 5_000) == .underfunded)
        #expect(state(0, budgeted: 0, goal: 0) == .funded)
        #expect(state(1_500, budgeted: -500, goal: -500) == .funded)
    }

    @Test func aLongGoalComparesTheBalance() {
        #expect(state(30_000, budgeted: 10_000, goal: 150_000, longGoal: true) == .underfunded)
        #expect(state(150_000, budgeted: 0, goal: 150_000, longGoal: true) == .funded)
    }

    /// Hide decimal places compares whole units, rounded half away from zero.
    @Test func hideDecimalPlacesRoundsEveryAmountFirst() {
        #expect(state(-40) == .negative)
        #expect(state(-40, currency: Self.wholeUnits) == .zero)
        #expect(state(40, currency: Self.wholeUnits) == .zero)
        #expect(state(-50, currency: Self.wholeUnits) == .negative)
        #expect(state(5_000, budgeted: 9_960, goal: 10_000) == .underfunded)
        #expect(state(5_000, budgeted: 9_960, goal: 10_000, currency: Self.wholeUnits) == .funded)
        #expect(state(5_000, budgeted: 250, goal: 300, currency: Self.wholeUnits) == .funded)
        #expect(state(5_000, budgeted: 140, goal: 149, currency: Self.wholeUnits) == .funded)
        #expect(state(.max, budgeted: .min, goal: .max, currency: Self.wholeUnits) == .underfunded)
    }
}
