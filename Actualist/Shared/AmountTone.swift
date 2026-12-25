import Foundation

/// The money tone of an amount, shared by the Budget screen's pill, the
/// widgets and the watch (this file is in every target). A bare amount has a
/// sign tone (`init(signOf:)`). A category balance also has `caution`: a stored template
/// goal that is not met (`BudgetGoalFundingStatus.State.tone`). Widget
/// snapshots store the raw values.
enum AmountTone: String, Codable, Sendable, Equatable {
    case positive
    case zero
    case negative
    case caution

    init(signOf minorUnits: Int) {
        self = minorUnits < 0 ? .negative : (minorUnits == 0 ? .zero : .positive)
    }
}
