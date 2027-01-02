import Foundation

/// The filters one report opens with, kept on this device for one budget and one report card.
struct RememberedReportFilters: Codable, Hashable, Sendable {
    /// The filters as last applied. A selection is nil while it is everything.
    private struct Choices: Codable, Hashable {
        let accountIDs: [String]?
        let categoryIDs: [String]?
        let includesOffBudget: Bool
        let includesHiddenCategories: Bool
        let includesUncategorized: Bool
        let transfers: ReportTransferFilter
    }

    /// Nil once the card's own filters were applied, so a remembered reset follows the card.
    private let choices: Choices?

    init(_ filters: ReportExplorerFilters, defaults: ReportExplorerFilters) {
        guard filters != defaults else {
            choices = nil
            return
        }
        choices = Choices(
            accountIDs: Self.chosenIDs(filters.accounts),
            categoryIDs: Self.chosenIDs(filters.categories),
            includesOffBudget: filters.includesOffBudget,
            includesHiddenCategories: filters.includesHiddenCategories,
            includesUncategorized: filters.includesUncategorized,
            transfers: filters.transfers
        )
    }

    /// The remembered filters. How transfers are told apart is the card's, not a choice.
    func filters(defaults: ReportExplorerFilters) -> ReportExplorerFilters {
        guard let choices else { return defaults }
        return ReportExplorerFilters(
            accounts: Self.selection(choices.accountIDs),
            categories: Self.selection(choices.categoryIDs),
            includesOffBudget: choices.includesOffBudget,
            includesHiddenCategories: choices.includesHiddenCategories,
            includesUncategorized: choices.includesUncategorized,
            transfers: choices.transfers,
            transferRule: defaults.transferRule
        )
    }

    /// The remembered filters as the budget's current accounts and categories allow.
    func filters(
        for metric: ReportExplorerMetric,
        defaults: ReportExplorerFilters,
        catalog: ReportExplorerFilterCatalog
    ) -> ReportExplorerFilters {
        filters(
            defaults: defaults,
            accountIDs: Set(catalog.accounts.map(\.id)),
            categoryIDs: Set(catalog.categories(for: metric).map(\.id))
        )
    }

    /// The remembered filters without accounts and categories the budget no longer has. Where
    /// everything chosen is gone, the card's own filters apply instead of an empty report.
    func filters(
        defaults: ReportExplorerFilters,
        accountIDs: Set<String>,
        categoryIDs: Set<String>
    ) -> ReportExplorerFilters {
        var filters = filters(defaults: defaults)
        guard choices != nil else { return filters }
        if let accounts = Self.remaining(filters.accounts, among: accountIDs) {
            filters.accounts = accounts
        } else {
            filters.accounts = defaults.accounts
            filters.includesOffBudget = defaults.includesOffBudget
        }
        if let categories = Self.remaining(filters.categories, among: categoryIDs) {
            filters.categories = categories
        } else {
            filters.categories = defaults.categories
            filters.includesHiddenCategories = defaults.includesHiddenCategories
            filters.includesUncategorized = defaults.includesUncategorized
        }
        return filters
    }

    /// Nil when a selection had items and none is left. None at all was a choice, so it stays.
    private static func remaining(
        _ selection: ReportFilterSelection, among available: Set<String>
    ) -> ReportFilterSelection? {
        guard case .only(let ids) = selection, !ids.isEmpty else { return selection }
        let kept = ids.intersection(available)
        guard !kept.isEmpty else { return nil }
        return kept == available ? .all : .only(kept)
    }

    private static func chosenIDs(_ selection: ReportFilterSelection) -> [String]? {
        guard case .only(let ids) = selection else { return nil }
        return ids.sorted()
    }

    private static func selection(_ ids: [String]?) -> ReportFilterSelection {
        ids.map { .only(Set($0)) } ?? .all
    }
}

/// Where a report's filters are remembered. Production uses the app settings.
@MainActor
protocol ReportFilterMemory: AnyObject {
    func rememberedReportFilters(for card: ReportCardKind, budgetID: String) -> RememberedReportFilters?
    func setRememberedReportFilters(_ remembered: RememberedReportFilters?, for card: ReportCardKind, budgetID: String)
}

extension ReportFilterMemory {
    /// What every card of `budgetID` remembers; a card that remembers nothing is left out.
    func rememberedReportFilters(budgetID: String) -> [ReportCardKind: RememberedReportFilters] {
        ReportCardKind.allCases.reduce(into: [:]) { filters, card in
            filters[card] = rememberedReportFilters(for: card, budgetID: budgetID)
        }
    }
}
