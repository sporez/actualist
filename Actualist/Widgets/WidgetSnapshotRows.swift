import Foundation

/// The money tone of an amount, shared by the Budget screen's pill and the
/// widgets (this file is in both targets). A bare amount has a sign tone
/// (`init(signOf:)`). A category balance also has `caution`: a stored template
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

/// What a status plate or balance pill reports.
enum WidgetStatus: Sendable, Equatable {
    case positive
    case caution
    case negative
    case neutral

    init(_ tone: AmountTone) {
        switch tone {
        case .positive: self = .positive
        case .zero: self = .neutral
        case .negative: self = .negative
        case .caution: self = .caution
        }
    }
}

struct WidgetCategoryBalanceRow: Equatable, Identifiable, Sendable {
    var id: String
    var name: String
    var formattedAvailable: String
    var availableMinorUnits: Int
    var month: String
    var spending: WidgetCategorySpending?
    var tone: AmountTone
}

enum WidgetCategoryBalanceCapacity {
    static let small = 1
    static let extraLarge = 16
    static let medium = 3
    static let large = 8

    static func maximum(for family: WidgetFamilySize) -> Int {
        switch family {
        case .small: small
        case .extraLarge: extraLarge
        case .medium: medium
        case .large: large
        }
    }
}

enum WidgetCategoryBalanceProjection {
    static func rows(
        selectedIDs: [String],
        snapshot: WidgetSnapshot?,
        now: Date = Date(),
        calendar: Calendar? = nil,
        limit: Int
    ) -> [WidgetCategoryBalanceRow] {
        guard let snapshot else {
            return []
        }
        guard snapshot.month == WidgetMonthID.current(now: now, calendar: calendar) else {
            return []
        }
        let byID = Dictionary(uniqueKeysWithValues: snapshot.categories.map { ($0.id, $0) })
        return selectedIDs.compactMap { id in
            guard let category = byID[id] else {
                return nil
            }
            return WidgetCategoryBalanceRow(
                id: category.id,
                name: category.displayName,
                formattedAvailable: category.formattedAvailable,
                availableMinorUnits: category.availableMinorUnits,
                month: snapshot.month,
                spending: category.spending,
                tone: category.balanceTone
            )
        }
        .prefix(max(limit, 0))
        .map { $0 }
    }
}

enum WidgetFamilySize: String, Sendable {
    case small
    case extraLarge
    case medium
    case large
}

enum WidgetCategoryBalanceState: Equatable, Sendable {
    case placeholder
    case needsApp
    case needsCategories
    case categoriesUnavailable
    case ready

    static func resolve(
        selectedIDs: [String],
        snapshot: WidgetSnapshot?,
        rows: [WidgetCategoryBalanceRow],
        now: Date = Date(),
        calendar: Calendar? = nil
    ) -> WidgetCategoryBalanceState {
        if selectedIDs.isEmpty {
            return .needsCategories
        }
        guard let snapshot else {
            return .needsApp
        }
        if snapshot.month != WidgetMonthID.current(now: now, calendar: calendar) {
            return .needsApp
        }
        if rows.isEmpty {
            return .categoriesUnavailable
        }
        return .ready
    }
}
