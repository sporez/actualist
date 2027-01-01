import Foundation
import Observation

enum ReportValueTone: Equatable {
    case neutral
    case positive
    case warning
    case danger
}

@MainActor
@Observable
final class ReportsViewModel {
    private(set) var snapshot: ReportsDashboardSnapshot?
    private(set) var displaySnapshot: ReportsDashboardSnapshot?
    private var snapshotOpening: ReportExplorerSessionIdentity?
    @ObservationIgnored private var snapshotFilters: [ReportCardKind: RememberedReportFilters] = [:]
    var snapshotBudgetID: String? { snapshotOpening?.budgetID }
    private(set) var range: ReportDateRange?
    private(set) var isLoading = true
    private(set) var isRefreshing = false
    private(set) var errorMessage: String?
    private(set) var isPrivacyModeEnabled = false
    private(set) var currency: BudgetCurrency = .usd
    @ObservationIgnored private var loadGeneration = OperationGeneration()
    @ObservationIgnored private var changes = BudgetChangeCursor()
    private var refreshToken = 0

    /// The dashboard copies the reports cache; a change to it reloads.
    static let followedCaches: Set<BudgetCache> = [.reports]

    static func loadContext(using appState: AppState) -> ReportExplorerSessionIdentity? {
        appState.settings.selectedBudgetID.map { appState.reportsRepository.reportExplorerSessionIdentity(budgetID: $0) }
    }

    /// What the open budget's cards remember; the dashboard loads again when it changes.
    static func rememberedFilters(using appState: AppState) -> [ReportCardKind: RememberedReportFilters] {
        appState.settings.selectedBudgetID.map { appState.rememberedReportFilters(budgetID: $0) } ?? [:]
    }

    func load(using appState: AppState, now: Date = ReportClock.now) async {
        guard let budgetID = appState.settings.selectedBudgetID else {
            errorMessage = "No budget is open. Open a budget to see reports."
            return
        }
        let repository = appState.reportsRepository
        changes.readStarting(latest: appState.localFirstStore.cacheCoherence.revisions.latest)
        await load(
            budgetID: budgetID,
            repository: repository,
            rememberedFilters: appState.rememberedReportFilters(budgetID: budgetID),
            privacyModeEnabled: appState.settings.randomizedDisplayValuesEnabled,
            currency: appState.localFirstStore.budgetCurrency(budgetID: budgetID),
            now: now
        )
    }

    func refresh(using appState: AppState, now: Date = ReportClock.now) async {
        guard let budgetID = appState.settings.selectedBudgetID else {
            return
        }

        await refresh(
            sync: { _ = await appState.refreshLocalFirstData(budgetID: budgetID, force: true) },
            // Shares the reload the sync's change signal asks for.
            reload: { await self.followChange(appState.dataRevision(of: Self.followedCaches), using: appState, now: now) }
        )
    }

    /// Reloads once for a change newer than the dashboard shows.
    func followChange(_ revision: UInt64?, using appState: AppState, now: Date = ReportClock.now) async {
        guard changes.isStale(revision) else { return }
        await load(using: appState, now: now)
    }

    /// `isRefreshing` belongs to the newest refresh: an earlier overlapping
    /// refresh finishing first must not clear it while that one still runs.
    func refresh(sync: () async -> Void, reload: () async -> Void) async {
        refreshToken += 1
        let token = refreshToken
        isRefreshing = true
        await sync()
        await reload()
        if token == refreshToken {
            isRefreshing = false
        }
    }

    func load(
        budgetID: String,
        repository: any ReportsRepositoryProtocol,
        rememberedFilters: [ReportCardKind: RememberedReportFilters] = [:],
        privacyModeEnabled: Bool,
        currency: BudgetCurrency = .usd,
        now: Date
    ) async {
        let request = loadGeneration.begin()
        let opening = repository.reportExplorerSessionIdentity(budgetID: budgetID)
        if snapshotOpening != opening {
            // Reimport can replace the database without changing the selected budget ID.
            snapshot = nil
            displaySnapshot = nil
            snapshotOpening = nil
        }
        let requestedRange = ReportDateRange.dashboard(through: now)
        range = requestedRange
        isPrivacyModeEnabled = privacyModeEnabled
        self.currency = currency
        errorMessage = nil

        if let cached = repository.cachedReportsDashboard(
            budgetID: budgetID, range: requestedRange, rememberedFilters: rememberedFilters
        ) {
            apply(cached, opening: opening, filters: rememberedFilters)
        }

        isLoading = snapshot == nil
        do {
            let fresh = try await repository.refreshReportsDashboard(
                budgetID: budgetID, range: requestedRange, rememberedFilters: rememberedFilters
            )
            guard loadGeneration.isCurrent(request, requiringNotCancelled: false),
                  repository.reportExplorerSessionIdentity(budgetID: budgetID) == opening else { return }
            apply(fresh, opening: opening, filters: rememberedFilters)
        } catch {
            guard loadGeneration.isCurrent(request, requiringNotCancelled: false),
                  repository.reportExplorerSessionIdentity(budgetID: budgetID) == opening else { return }
            // Cards that still count the earlier filters must not pass for the ones just applied.
            if snapshot == nil || snapshotFilters != rememberedFilters {
                errorMessage = error.userFacingMessage
            }
            isLoading = false
            return
        }
        isLoading = false
    }

    func updatePrivacyMode(_ isEnabled: Bool) {
        isPrivacyModeEnabled = isEnabled
        if let snapshot {
            displaySnapshot = sanitized(snapshot)
        }
    }

    var netWorthSubtitle: String {
        guard let range else { return "" }
        return ReportCalendar.rangeTitle(startDay: range.startDay, endDay: range.endDay)
    }

    var netWorthHeadline: String { currency.formatted(displaySnapshot?.netWorth.balance ?? 0) }
    var netWorthChangeText: String { currency.signedFormatted(displaySnapshot?.netWorth.change ?? 0) }
    var netWorthTone: ReportValueTone { comparisonTone(displaySnapshot?.netWorth.change ?? 0) }

    var cashFlowSubtitle: String {
        displaySnapshot.map { ReportCalendar.monthTitle($0.cashFlow.month) } ?? ""
    }
    var cashFlowHeadline: String { currency.signedFormatted(displaySnapshot?.cashFlow.net ?? 0) }
    var cashFlowTone: ReportValueTone { comparisonTone(displaySnapshot?.cashFlow.net ?? 0) }
    var cashFlowIncomeText: String { currency.formatted(displaySnapshot?.cashFlow.income ?? 0) }
    var cashFlowExpenseText: String { currency.formatted(displaySnapshot?.cashFlow.expenses ?? 0) }
    var uncategorizedText: String? {
        guard let value = displaySnapshot?.cashFlow.uncategorized, value != 0 else { return nil }
        return "Uncategorized spending: \(currency.formatted(value))"
    }

    var monthComparisonSubtitle: String {
        guard let report = displaySnapshot?.monthComparison else { return "" }
        return "Compare \(ReportCalendar.shortMonthTitle(report.currentMonth)) with \(ReportCalendar.shortMonthTitle(report.comparisonMonth))"
    }
    var monthComparisonHeadline: String { currency.signedFormatted(displaySnapshot?.monthComparison.variance ?? 0) }
    var monthComparisonTone: ReportValueTone { overspendingTone(displaySnapshot?.monthComparison.variance ?? 0) }

    var budgetOverviewSubtitle: String {
        guard let month = displaySnapshot?.budgetOverview.month else { return "" }
        return "Compare \(ReportCalendar.shortMonthTitle(month)) with budgeted"
    }
    var budgetOverviewHeadline: String { currency.signedFormatted(displaySnapshot?.budgetOverview.variance ?? 0) }
    var budgetOverviewTone: ReportValueTone { overspendingTone(displaySnapshot?.budgetOverview.variance ?? 0) }

    var threeMonthAverageSubtitle: String {
        guard let month = displaySnapshot?.threeMonthAverage.month else { return "" }
        return "Compare \(ReportCalendar.shortMonthTitle(month)) with the last 3 months"
    }
    var threeMonthAverageHeadline: String { currency.signedFormatted(displaySnapshot?.threeMonthAverage.variance ?? 0) }
    var threeMonthAverageTone: ReportValueTone { overspendingTone(displaySnapshot?.threeMonthAverage.variance ?? 0) }

    var calendarRangeTitle: String {
        guard let months = displaySnapshot?.transactionCalendar,
              let first = months.first?.month,
              let last = months.last?.month else {
            return ""
        }
        return "\(ReportCalendar.shortMonthTitle(first)) – \(ReportCalendar.shortMonthTitle(last))"
    }

    var weekdaySymbols: [String] {
        let symbols = ReportCalendar.gregorianUTC.veryShortStandaloneWeekdaySymbols
        guard symbols.count == 7 else { return ["S", "M", "T", "W", "T", "F", "S"] }
        let offset = displaySnapshot?.calendarFirstWeekdayIndex ?? 0
        return Array(symbols[offset...] + symbols[..<offset])
    }

    func calendarIntensity(_ amount: Int) -> Double {
        guard amount != 0, calendarMaximum > 0 else { return 0 }
        return max(0.22, min(Double(amount.magnitude) / Double(calendarMaximum), 1))
    }

    func calendarDayAccessibility(_ day: TransactionCalendarDay) -> String {
        let date = ReportCalendar.longDayTitle(day.dayID)
        return "\(date), income \(currency.formatted(day.income)), expenses \(currency.formatted(day.expenses))"
    }

    func calendarMonthIncome(_ month: TransactionCalendarMonth) -> String { currency.formatted(month.income) }
    func calendarMonthExpenses(_ month: TransactionCalendarMonth) -> String { currency.formatted(month.expenses) }

    func explorerDefaultFilters(for reportCard: ReportCardKind) -> ReportExplorerFilters {
        reportCard.explorerDefaultFilters(calendarTransfers: snapshot?.calendarTransfers ?? .all)
    }

    var netWorthAccessibility: String {
        "Net worth \(netWorthHeadline), change \(netWorthChangeText), \(netWorthSubtitle)"
    }
    var cashFlowAccessibility: String {
        "Cash flow \(cashFlowHeadline), income \(cashFlowIncomeText), expenses \(cashFlowExpenseText), \(cashFlowSubtitle)"
    }
    var monthComparisonAccessibility: String {
        "This month: \(monthComparisonHeadline). \(monthComparisonSubtitle)"
    }
    var budgetOverviewAccessibility: String {
        "Budget overview: \(budgetOverviewHeadline). \(budgetOverviewSubtitle)"
    }
    var threeMonthAverageAccessibility: String {
        "3-month average: \(threeMonthAverageHeadline). \(threeMonthAverageSubtitle)"
    }

    private var calendarMaximum: UInt {
        displaySnapshot?.transactionCalendar
            .flatMap(\.days)
            .reduce(0) { max($0, max($1.income.magnitude, $1.expenses.magnitude)) } ?? 0
    }

    private func apply(
        _ snapshot: ReportsDashboardSnapshot,
        opening: ReportExplorerSessionIdentity,
        filters: [ReportCardKind: RememberedReportFilters]
    ) {
        snapshotOpening = opening
        snapshotFilters = filters
        self.snapshot = snapshot
        displaySnapshot = sanitized(snapshot)
    }

    private func sanitized(_ snapshot: ReportsDashboardSnapshot) -> ReportsDashboardSnapshot {
        guard isPrivacyModeEnabled else { return snapshot }

        let netWorthPoints = snapshot.netWorth.points.map {
            ReportValuePoint(dayID: $0.dayID, value: masked($0.value, seed: "reports-net-worth-\($0.dayID)", maximumDollars: 250_000))
        }
        let netWorthBalance = netWorthPoints.last?.value ?? 0
        let netWorthChange = netWorthBalance - (netWorthPoints.first?.value ?? netWorthBalance)

        let income = masked(snapshot.cashFlow.income, seed: "reports-cash-income", maximumDollars: 25_000)
        let expenses = masked(snapshot.cashFlow.expenses, seed: "reports-cash-expenses", maximumDollars: 25_000)
        let uncategorized = masked(snapshot.cashFlow.uncategorized, seed: "reports-cash-uncategorized", maximumDollars: 2_500)

        let monthPoints = snapshot.monthComparison.points.map { point in
            DailyComparisonPoint(
                day: point.day,
                current: point.current.map { masked($0, seed: "reports-month-current-\(point.day)", maximumDollars: 25_000) },
                comparison: masked(point.comparison, seed: "reports-month-previous-\(point.day)", maximumDollars: 25_000)
            )
        }
        let lastComparableMonth = monthPoints.last(where: { $0.current != nil })
        let monthVariance = (lastComparableMonth?.current ?? 0) - (lastComparableMonth?.comparison ?? 0)

        let budgetActual = snapshot.budgetOverview.actualPoints.map {
            ReportValuePoint(dayID: $0.dayID, value: masked($0.value, seed: "reports-budget-actual-\($0.dayID)", maximumDollars: 25_000))
        }
        let budgetReference = snapshot.budgetOverview.budgetPoints.map {
            ReportValuePoint(dayID: $0.dayID, value: masked($0.value, seed: "reports-budget-reference-\($0.dayID)", maximumDollars: 25_000))
        }
        let budgetActualTotal = budgetActual.last?.value ?? 0
        let budgetReferenceTotal = budgetActual.indices.last.map { budgetReference[$0].value } ?? 0

        let averagePoints = snapshot.threeMonthAverage.points.map { point in
            DailyComparisonPoint(
                day: point.day,
                current: point.current.map { masked($0, seed: "reports-average-current-\(point.day)", maximumDollars: 25_000) },
                comparison: masked(point.comparison, seed: "reports-average-history-\(point.day)", maximumDollars: 25_000)
            )
        }
        let lastComparableAverage = averagePoints.last(where: { $0.current != nil })
        let currentExpenses = lastComparableAverage?.current ?? 0
        let averageExpenses = lastComparableAverage?.comparison ?? 0

        let calendar = snapshot.transactionCalendar.map { month in
            let days = month.days.map { day in
                TransactionCalendarDay(
                    dayID: day.dayID,
                    day: day.day,
                    income: masked(day.income, seed: "reports-calendar-income-\(day.dayID)", maximumDollars: 5_000),
                    expenses: masked(day.expenses, seed: "reports-calendar-expenses-\(day.dayID)", maximumDollars: 5_000)
                )
            }
            return TransactionCalendarMonth(
                month: month.month,
                leadingBlankCount: month.leadingBlankCount,
                days: days,
                income: days.reduce(0) { $0 + $1.income },
                expenses: days.reduce(0) { $0 + $1.expenses }
            )
        }

        return ReportsDashboardSnapshot(
            range: snapshot.range,
            hasData: snapshot.hasData,
            netWorth: NetWorthReport(points: netWorthPoints, balance: netWorthBalance, change: netWorthChange),
            cashFlow: CashFlowSummary(
                month: snapshot.cashFlow.month,
                income: income,
                expenses: expenses,
                net: income - expenses,
                uncategorized: uncategorized
            ),
            monthComparison: MonthComparisonReport(
                currentMonth: snapshot.monthComparison.currentMonth,
                comparisonMonth: snapshot.monthComparison.comparisonMonth,
                points: monthPoints,
                variance: monthVariance
            ),
            budgetOverview: BudgetOverviewReport(
                month: snapshot.budgetOverview.month,
                actualPoints: budgetActual,
                budgetPoints: budgetReference,
                actualExpenses: budgetActualTotal,
                budgetedExpenses: budgetReferenceTotal,
                variance: budgetActualTotal - budgetReferenceTotal
            ),
            threeMonthAverage: ThreeMonthAverageReport(
                month: snapshot.threeMonthAverage.month,
                points: averagePoints,
                currentExpenses: currentExpenses,
                averageExpenses: averageExpenses,
                variance: currentExpenses - averageExpenses
            ),
            transactionCalendar: calendar,
            calendarTransfers: snapshot.calendarTransfers,
            calendarFirstWeekdayIndex: snapshot.calendarFirstWeekdayIndex,
            filteredCards: snapshot.filteredCards
        )
    }

    private func masked(_ amount: Int, seed: String, maximumDollars: Int) -> Int {
        guard amount != 0 else { return 0 }
        return PrivacyDisplay.amount(
            amount,
            seed: seed,
            currency: currency,
            minimumDollars: 4,
            maximumDollars: maximumDollars
        )
    }

    private func comparisonTone(_ amount: Int) -> ReportValueTone {
        if amount > 0 { return .positive }
        if amount < 0 { return .danger }
        return .neutral
    }

    private func overspendingTone(_ amount: Int) -> ReportValueTone {
        if amount > 0 { return .danger }
        if amount < 0 { return .positive }
        return .neutral
    }
}
