import Foundation
import Testing
@testable import Actualist

/// Remember Filters: what one report keeps on this device for one budget.
@MainActor
struct RememberedReportFiltersTests {
    private static let cashFlowDefaults = ReportCardKind.cashFlow.explorerDefaultFilters(calendarTransfers: .all)
    private static let chosen = ReportExplorerFilters(
        accounts: .only(["checking"]), categories: .only(["food", "rent"]), includesOffBudget: true,
        includesHiddenCategories: false, includesUncategorized: false, transfers: .all
    )

    private func makeState(_ defaults: UserDefaults) -> AppState {
        AppState(settingsStore: AppSettingsStore(defaults: defaults))
    }

    private func report(
        _ card: ReportCardKind = .cashFlow, budgetID: String = "budget", in state: AppState,
        defaults: ReportExplorerFilters? = nil
    ) -> ReportExplorerViewModel {
        let model = ReportExplorerViewModel(reportCard: card, defaultFilters: defaults)
        model.openFilters(budgetID: budgetID, memory: state)
        return model
    }

    private func draft(
        _ filters: ReportExplorerFilters, remember: Bool, in model: ReportExplorerViewModel
    ) -> ReportExplorerFilterDraft {
        ReportExplorerFilterDraft(
            filters: filters, remembersFilters: remember, defaults: model.defaultFilters, accounts: [], categories: []
        )
    }

    @Test func appliedFiltersReopenOnlyForTheirBudgetAndReportAcrossARelaunch() throws {
        let defaults = try #require(UserDefaults(suiteName: "ActualistTests.\(UUID().uuidString)"))
        let state = makeState(defaults)
        let first = report(in: state)
        #expect(!first.remembersFilters)
        let range = first.query
        first.apply(draft(Self.chosen, remember: true, in: first), memory: state)
        #expect(first.remembersFilters)

        let relaunched = makeState(defaults)
        let reopened = report(in: relaunched)
        #expect(reopened.filters == Self.chosen)
        #expect(reopened.remembersFilters)
        #expect(reopened.query.startDay == range.startDay && reopened.query.interval == range.interval)
        for other in [report(.monthComparison, in: relaunched), report(budgetID: "other", in: relaunched)] {
            #expect(other.filters == other.defaultFilters)
            #expect(!other.remembersFilters)
        }

        // A report left open across a budget switch takes the new budget's filters. Loading the
        // same budget again keeps the ones on screen.
        reopened.openFilters(budgetID: "other", memory: relaunched)
        #expect(reopened.filters == Self.cashFlowDefaults)
        #expect(!reopened.remembersFilters)
        reopened.applyFilters(Self.chosen)
        reopened.openFilters(budgetID: "other", memory: relaunched)
        #expect(reopened.filters == Self.chosen)
    }

    @Test func onlyApplyChangesWhatAReportRemembers() throws {
        let state = makeState(try #require(UserDefaults(suiteName: "ActualistTests.\(UUID().uuidString)")))
        let calendarDefaults = ReportCardKind.transactionCalendar.explorerDefaultFilters(calendarTransfers: .nonTransfers)
        func calendar(_ defaults: ReportExplorerFilters = calendarDefaults) -> ReportExplorerViewModel {
            report(.transactionCalendar, in: state, defaults: defaults)
        }
        // Off, the applied filters last as long as the report is open.
        var model = calendar()
        model.apply(draft(Self.chosen, remember: false, in: model), memory: state)
        #expect(model.filters.accounts == Self.chosen.accounts)
        #expect(state.settings.rememberedReportFiltersByBudgetID.isEmpty)
        #expect(calendar().filters == calendarDefaults)

        model = calendar()
        model.apply(draft(Self.chosen, remember: true, in: model), memory: state)
        // The transfer rule is the card's, not a choice.
        #expect(calendar().filters.transferRule == .link)

        // A dismissed draft was never applied.
        var dismissed = draft(calendar().filters, remember: true, in: model)
        dismissed.reset()
        dismissed.remembersFilters = false
        #expect(calendar().filters.accounts == Self.chosen.accounts)

        // An applied reset is remembered as the card's own filters, whatever they become.
        var reset = draft(calendar().filters, remember: true, in: model)
        reset.reset()
        #expect(reset.remembersFilters)
        model.apply(reset, memory: state)
        #expect(model.filters == calendarDefaults)
        let changedCard = ReportCardKind.transactionCalendar.explorerDefaultFilters(calendarTransfers: .transfers)
        #expect(calendar(changedCard).filters == changedCard)
        #expect(calendar(changedCard).remembersFilters)

        // Turning it off forgets, and leaves the report on screen as applied.
        model.apply(draft(Self.chosen, remember: false, in: model), memory: state)
        #expect(model.filters.accounts == Self.chosen.accounts)
        #expect(!calendar().remembersFilters)
        #expect(calendar().filters == calendarDefaults)
        #expect(state.settings.rememberedReportFiltersByBudgetID.isEmpty)
    }

    /// The budget has checking and savings, food and rent.
    @Test(arguments: [
        (ReportFilterSelection.only(["checking", "gone"]), ReportFilterSelection.only(["checking"]), true),
        // Nothing chosen is left, so the card decides about accounts again.
        (.only(["gone"]), .all, false),
        // Only the excluded account is gone: nothing is excluded any more.
        (.only(["checking", "savings"]), .all, true),
        // None was a choice of its own.
        (.only([]), .only([]), true),
        (.all, .all, true),
    ])
    func accountsTheBudgetNoLongerHasAreLeftOut(
        remembered: ReportFilterSelection, restored: ReportFilterSelection, keepsOffBudget: Bool
    ) {
        var filters = Self.chosen
        filters.accounts = remembered
        let result = RememberedReportFilters(filters, defaults: Self.cashFlowDefaults).filters(
            defaults: Self.cashFlowDefaults, accountIDs: ["checking", "savings"], categoryIDs: ["food"]
        )
        #expect(result.accounts == restored)
        #expect(result.includesOffBudget == keepsOffBudget)
        #expect(result.categories == .all)
        #expect(!result.includesUncategorized)
        #expect(result.transfers == .all)
    }

    @Test func categoriesAllGoneBringBackTheCardsCategoryFilters() {
        let result = RememberedReportFilters(Self.chosen, defaults: Self.cashFlowDefaults).filters(
            defaults: Self.cashFlowDefaults, accountIDs: ["checking", "savings"], categoryIDs: ["travel"]
        )
        #expect(result.accounts == .only(["checking"]))
        #expect(result.categories == .all)
        #expect(result.includesUncategorized && result.includesHiddenCategories)
    }
}
