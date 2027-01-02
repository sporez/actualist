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
        #expect(model.activeFilterTitle == "Filters")
        #expect(state.settings.rememberedReportFiltersByBudgetID.isEmpty)
        #expect(calendar().filters == calendarDefaults)
        #expect(calendar().activeFilterTitle == nil)

        model = calendar()
        model.apply(draft(Self.chosen, remember: true, in: model), memory: state)
        #expect(calendar().activeFilterTitle == "Remembered Filters")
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
        #expect(model.activeFilterTitle == nil)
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

    /// From an applied filter to the numbers on the Reports screen. Checking and the off-budget
    /// brokerage hold 1,360.01 of the budget's 1,385.01.
    @Test func theReportsScreenCountsRememberedFiltersAndNoOthers() async throws {
        let defaults = try #require(UserDefaults(suiteName: "ActualistTests.\(UUID().uuidString)"))
        let now = try #require(ReportCalendar.gregorianLocal.date(
            from: DateComponents(year: 2026, month: 1, day: 23, hour: 12)
        ))
        let database = try await TestDatabaseFixtures.openedDatabase(at: ReportExplorerTests().makeFixture())
        func launch(_ budgetID: String) -> AppState {
            let store = LocalFirstActualStore()
            store.installTestSession(database: database, budgetID: budgetID)
            let state = AppState(settingsStore: AppSettingsStore(defaults: defaults), localFirstStore: store)
            state.settings.selectedBudgetID = budgetID
            return state
        }
        let netWorthOnly: Set<ReportCardKind> = [.netWorth]
        let state = launch("budget")
        let dashboard = ReportsViewModel()
        let detail = ReportExplorerViewModel(reportCard: .netWorth, now: now)
        detail.openFilters(budgetID: "budget", memory: state)
        var chosen = detail.filters
        chosen.accounts = .only(["checking", "brokerage"])

        for remember in [false, true] {
            detail.apply(draft(chosen, remember: remember, in: detail), memory: state)
            await detail.load(using: state)
            await dashboard.load(using: state, now: now)
            let expected = remember ? 136_001 : 138_501
            #expect(detail.snapshot?.totals.endingBalance == 136_001)
            #expect(dashboard.snapshot?.netWorth.balance == expected)
            #expect(dashboard.snapshot?.netWorth.points.last?.value == expected)
            #expect(dashboard.netWorthAccessibility.contains(BudgetCurrency.usd.formatted(expected)))
            #expect(dashboard.snapshot?.filteredCards == (remember ? netWorthOnly : []))
        }
        // Shortcuts read the same cache without filters.
        let range = try #require(dashboard.range)
        let shortcut = state.localFirstStore.reports.cachedReportsDashboard(budgetID: "budget", range: range)
        #expect(shortcut?.netWorth.balance == 138_501)

        let relaunched = launch("budget")
        let reopened = ReportsViewModel()
        await reopened.load(using: relaunched, now: now)
        #expect(reopened.snapshot?.netWorth.balance == 136_001)
        reopened.updatePrivacyMode(true)
        #expect(reopened.displaySnapshot?.netWorth.balance != 136_001)
        #expect(reopened.displaySnapshot?.filteredCards == netWorthOnly)

        let otherState = launch("other")
        let other = ReportsViewModel()
        await other.load(using: otherState, now: now)
        #expect(other.snapshot?.netWorth.balance == 138_501)

        // An applied reset and turning Remember off both give the card back. The report keeps what was applied.
        for (filters, remember) in [(detail.defaultFilters, true), (chosen, false)] {
            detail.apply(draft(chosen, remember: true, in: detail), memory: state)
            await dashboard.load(using: state, now: now)
            #expect(dashboard.snapshot?.filteredCards == netWorthOnly)
            detail.apply(draft(filters, remember: remember, in: detail), memory: state)
            await dashboard.load(using: state, now: now)
            #expect(dashboard.snapshot?.netWorth.balance == 138_501)
            #expect(dashboard.snapshot?.filteredCards.isEmpty == true)
            #expect(detail.filters == filters)
        }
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
