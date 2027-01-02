import Foundation
import GRDB

private struct RawCalendarActivityDay: Sendable {
    let dayID: String
    let isInflow: Bool
    let amount: Int
}

/// What the cards with remembered filters count instead of the rows the other cards share.
private struct FilteredCardRows: Sendable {
    var cards: Set<ReportCardKind> = []
    var netWorthDays: [RawNetWorthDay]?
    var activityDays: [ReportCardKind: [RawReportActivityDay]] = [:]
    var uncategorized: Int?
    var budgetedExpenses: Int?
}

enum ReportDashboardSQL {
    static func fetchNetWorthReport(range: ReportDateRange, in database: isolated BudgetDatabase) throws -> NetWorthReport {
        let end = ReportCalendar.dayID(month: range.anchorMonth, day: max(ReportCalendar.days(in: range.anchorMonth), 1))
        let rows = try database.queue.read { db in try reportNetWorthDays(through: end, in: database, db: db) }
        return try buildNetWorth(range: range, rows: rows)
    }

    /// A card with an entry in `rememberedFilters` counts those filters, over the same days as without them.
    static func fetchReportsDashboard(
        range: ReportDateRange,
        rememberedFilters: [ReportCardKind: RememberedReportFilters] = [:],
        in database: isolated BudgetDatabase
    ) throws -> ReportsDashboardSnapshot {
        let anchorMonthEnd = ReportCalendar.dayID(
            month: range.anchorMonth,
            day: max(ReportCalendar.days(in: range.anchorMonth), 1)
        )
        let calendarStartMonth = ReportCalendar.shiftedMonth(range.anchorMonth, by: -2)
        let calendarStartDay = ReportCalendar.dayID(month: calendarStartMonth, day: 1)
        let raw = try database.queue.read { db in
            let calendarTransferFilter = try reportCalendarTransferFilter(in: database, db: db)
            return (
                calendarTransfers: calendarTransferFilter,
                firstWeekday: ReportCalendar.firstWeekdayIndex(
                    preference: try SyncedPreferences.value(.firstDayOfWeekIdx, in: database, db: db)
                ),
                netWorth: try reportNetWorthDays(through: anchorMonthEnd, in: database, db: db),
                activity: try ReportInputSQL.reportActivityDays(from: range.startDay, through: anchorMonthEnd, in: database, db: db),
                calendarActivity: try reportCalendarActivityDays(
                    from: calendarStartDay,
                    through: anchorMonthEnd,
                    transferFilter: calendarTransferFilter,
                    in: database,
                    db: db
                ),
                budgetedExpenses: try ReportInputSQL.reportBudgetedExpenses(month: range.anchorMonth, in: database, db: db),
                filtered: try filteredCardRows(
                    range: range,
                    through: anchorMonthEnd,
                    rememberedFilters: rememberedFilters,
                    calendarTransfers: calendarTransferFilter,
                    in: database,
                    db: db
                )
            )
        }
        return try buildReportsDashboard(
            range: range,
            netWorthDays: raw.netWorth,
            activityDays: raw.activity,
            calendarActivityDays: raw.calendarActivity,
            calendarTransfers: raw.calendarTransfers,
            firstWeekday: raw.firstWeekday,
            budgetedExpenses: raw.budgetedExpenses,
            filtered: raw.filtered
        )
    }

    /// Resolves the remembered filters and reads their rows as the report's detail does, in the same
    /// transaction as the other cards. A card whose filters come down to its defaults is left out.
    private static func filteredCardRows(
        range: ReportDateRange,
        through endDay: String,
        rememberedFilters: [ReportCardKind: RememberedReportFilters],
        calendarTransfers: ReportTransferFilter,
        in database: isolated BudgetDatabase,
        db: Database
    ) throws -> FilteredCardRows {
        var result = FilteredCardRows()
        guard !rememberedFilters.isEmpty else { return result }
        let catalog = try ReportInputSQL.reportExplorerFilterCatalog(in: database, db: db)
        for (card, remembered) in rememberedFilters {
            let metric = card.explorerMetric
            let defaults = card.explorerDefaultFilters(calendarTransfers: calendarTransfers)
            let filters = remembered.filters(for: metric, defaults: defaults, catalog: catalog)
            guard filters.differ(from: defaults, for: metric) else { continue }
            result.cards.insert(card)

            let startMonth = ReportCalendar.shiftedMonth(range.anchorMonth, by: -comparedMonths(for: card))
            func query(_ filters: ReportExplorerFilters) -> ReportExplorerQuery {
                ReportExplorerQuery(
                    metric: metric,
                    startDay: ReportCalendar.dayID(month: startMonth, day: 1),
                    endDay: endDay,
                    interval: .day,
                    filters: filters
                )
            }
            if card == .netWorth {
                result.netWorthDays = try ReportExplorerSQL.reportExplorerBalanceChanges(
                    query: query(filters), catalog: catalog, in: database, db: db
                )
                continue
            }
            result.activityDays[card] = try ReportExplorerSQL.reportExplorerActivityDays(
                query: query(filters), catalog: catalog, in: database, db: db
            )
            if card == .budgetOverview {
                result.budgetedExpenses = try ReportExplorerSQL.reportExplorerBudgetedExpenses(
                    month: range.anchorMonth, query: query(filters), catalog: catalog, in: database, db: db
                )
            }
            if card == .cashFlow, filters.transfers != .nonTransfers {
                // A counted transfer has no category either, but it is not uncategorized spending.
                var uncategorized = filters
                uncategorized.categories = .only([])
                uncategorized.transfers = .nonTransfers
                result.uncategorized = try ReportArithmetic.sum(ReportExplorerSQL.reportExplorerActivityDays(
                    query: query(uncategorized), catalog: catalog, in: database, db: db
                ).map(\.amount))
            }
        }
        return result
    }

    /// How many months before the anchor month a card's activity reaches back to.
    private static func comparedMonths(for card: ReportCardKind) -> Int {
        switch card {
        case .netWorth, .cashFlow, .budgetOverview: 0
        case .monthComparison: 1
        case .transactionCalendar: 2
        case .threeMonthAverage: 3
        }
    }

    private static func reportNetWorthDays(through endDay: String, in database: isolated BudgetDatabase, db: Database) throws -> [RawNetWorthDay] {
        guard try database.tableExists("transactions", db: db), try database.tableExists("accounts", db: db) else {
            return []
        }

        let transactionColumns = try database.columnSet(for: "transactions", db: db)
        let accountColumns = try database.columnSet(for: "accounts", db: db)
        let split = TransactionSplitQueryExpressions(columns: transactionColumns)
        let normalizedDate = database.normalizedDateExpression(split.qualifiedDate)

        let rows = try Row.fetchAll(
            db,
            sql: """
                SELECT \(normalizedDate) AS day, SUM(\(split.qualifiedAmount)) AS amount
                FROM transactions t
                JOIN accounts a ON a.id = \(split.qualifiedAccount)
                \(split.parentJoin())
                WHERE \(split.liveInlinePredicate())
                  AND \(database.predicateForLiveRows(columns: accountColumns, tableAlias: "a"))
                  AND \(normalizedDate) <= ?
                GROUP BY \(normalizedDate)
                ORDER BY \(normalizedDate)
                """,
            arguments: [endDay]
        )

        let days = rows.compactMap { row -> RawNetWorthDay? in
            guard let dayID = SQLiteValueCoercion.lenientString(row["day"]) else { return nil }
            return RawNetWorthDay(
                dayID: dayID,
                amount: row["amount"] ?? 0
            )
        }
        return try ReportTransferAlignment.align(
            days,
            legs: try ReportInputSQL.reportTransferLegs(accountIDs: nil, in: database, db: db),
            through: endDay
        )
    }

    private static func reportCalendarActivityDays(
        from startDay: String,
        through endDay: String,
        transferFilter: ReportTransferFilter,
        in database: isolated BudgetDatabase,
        db: Database
    ) throws -> [RawCalendarActivityDay] {
        guard try database.tableExists("transactions", db: db), try database.tableExists("accounts", db: db) else {
            return []
        }

        let transactionColumns = try database.columnSet(for: "transactions", db: db)
        let accountColumns = try database.columnSet(for: "accounts", db: db)
        let split = TransactionSplitQueryExpressions(columns: transactionColumns)
        let normalizedDate = database.normalizedDateExpression(split.qualifiedDate)
        let isInflowExpression = "CASE WHEN \(split.qualifiedAmount) > 0 THEN 1 ELSE 0 END"
        let transferPredicate: String
        if let transferredID = TransactionRowColumns.transferID(in: transactionColumns) {
            switch transferFilter {
            case .all:
                transferPredicate = "1"
            case .transfers:
                transferPredicate = "t.\(transferredID) IS NOT NULL AND t.\(transferredID) != ''"
            case .nonTransfers:
                transferPredicate = "t.\(transferredID) IS NULL OR t.\(transferredID) = ''"
            }
        } else {
            transferPredicate = transferFilter == .transfers ? "0" : "1"
        }

        let rows = try Row.fetchAll(
            db,
            sql: """
                SELECT \(normalizedDate) AS day,
                       \(isInflowExpression) AS is_inflow,
                       SUM(\(split.qualifiedAmount)) AS amount
                FROM transactions t
                JOIN accounts a ON a.id = \(split.qualifiedAccount)
                \(split.parentJoin())
                WHERE \(split.liveInlinePredicate())
                  AND \(database.predicateForLiveRows(columns: accountColumns, tableAlias: "a"))
                  AND \(normalizedDate) BETWEEN ? AND ?
                  AND (\(transferPredicate))
                GROUP BY \(normalizedDate), \(isInflowExpression)
                ORDER BY \(normalizedDate)
                """,
            arguments: [startDay, endDay]
        )

        return rows.compactMap { row in
            guard let dayID = SQLiteValueCoercion.lenientString(row["day"]) else { return nil }
            return RawCalendarActivityDay(
                dayID: dayID,
                isInflow: SQLiteValueCoercion.lenientBool(row["is_inflow"]),
                amount: row["amount"] ?? 0
            )
        }
    }

    private static func reportCalendarTransferFilter(in database: isolated BudgetDatabase, db: Database) throws -> ReportTransferFilter {
        guard try database.tableExists("dashboard", db: db) else { return .all }
        let columns = try database.columnSet(for: "dashboard", db: db)
        guard columns.contains("type"), columns.contains("meta") else { return .all }
        let ordering = ["y", "x"].filter(columns.contains).joined(separator: ", ")
        let orderClause = ordering.isEmpty ? "" : "ORDER BY \(ordering)"
        let row = try Row.fetchOne(
            db,
            sql: """
                SELECT meta
                FROM dashboard
                WHERE \(database.predicateForLiveRows(columns: columns))
                  AND type = 'calendar-card'
                \(orderClause)
                LIMIT 1
                """
        )
        guard let meta = SQLiteValueCoercion.lenientString(row?["meta"]),
              let data = meta.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let conditions = object["conditions"] as? [[String: Any]] else {
            return .all
        }

        for condition in conditions where condition["field"] as? String == "transfer" && condition["op"] as? String == "is" {
            if let value = condition["value"] as? Bool {
                return value ? .transfers : .nonTransfers
            }
            if let value = condition["value"] as? NSNumber {
                return value.boolValue ? .transfers : .nonTransfers
            }
        }
        return .all
    }

    private static func buildReportsDashboard(
        range: ReportDateRange,
        netWorthDays: [RawNetWorthDay],
        activityDays: [RawReportActivityDay],
        calendarActivityDays: [RawCalendarActivityDay],
        calendarTransfers: ReportTransferFilter,
        firstWeekday: Int,
        budgetedExpenses: Int,
        filtered: FilteredCardRows
    ) throws -> ReportsDashboardSnapshot {
        let sharedActivity = try dailyActivity(activityDays)
        func activityByDay(_ card: ReportCardKind) throws -> [String: ReportDailyActivity] {
            guard let rows = filtered.activityDays[card] else { return sharedActivity }
            return try dailyActivity(rows)
        }
        let filteredCalendarDays = filtered.activityDays[.transactionCalendar]?.map {
            RawCalendarActivityDay(dayID: $0.dayID, isInflow: $0.isInflow, amount: $0.amount)
        }

        let netWorth = try buildNetWorth(range: range, rows: filtered.netWorthDays ?? netWorthDays)
        let cashFlow = try buildCashFlow(
            range: range,
            activityByDay: activityByDay(.cashFlow),
            filteredUncategorized: filtered.uncategorized
        )
        let monthComparison = try buildMonthComparison(range: range, activityByDay: activityByDay(.monthComparison))
        let budgetOverview = try buildBudgetOverview(
            range: range,
            activityByDay: activityByDay(.budgetOverview),
            budgetedExpenses: filtered.budgetedExpenses ?? budgetedExpenses
        )
        let threeMonthAverage = try buildThreeMonthAverage(range: range, activityByDay: activityByDay(.threeMonthAverage))
        let calendar = try buildTransactionCalendar(
            range: range,
            activityDays: filteredCalendarDays ?? calendarActivityDays,
            firstWeekday: firstWeekday
        )

        return ReportsDashboardSnapshot(
            range: range,
            // The budget's data, whatever the cards count: without cards no filter could be changed back.
            hasData: !netWorthDays.isEmpty || !activityDays.isEmpty || !calendarActivityDays.isEmpty || budgetedExpenses != 0,
            netWorth: netWorth,
            cashFlow: cashFlow,
            monthComparison: monthComparison,
            budgetOverview: budgetOverview,
            threeMonthAverage: threeMonthAverage,
            transactionCalendar: calendar,
            calendarTransfers: calendarTransfers,
            calendarFirstWeekdayIndex: firstWeekday,
            filteredCards: filtered.cards
        )
    }

    private static func dailyActivity(_ rows: [RawReportActivityDay]) throws -> [String: ReportDailyActivity] {
        var activityByDay: [String: ReportDailyActivity] = [:]
        for row in rows {
            var activity = activityByDay[row.dayID] ?? ReportDailyActivity()
            if row.categoryID == nil {
                if !row.isTransfer {
                    activity.uncategorized = try ReportArithmetic.add(activity.uncategorized, row.amount)
                }
            }
            if !row.isTransfer, row.isInflow {
                activity.income = try ReportArithmetic.add(activity.income, row.amount)
            } else if !row.isTransfer, row.amount < 0 {
                activity.expenses = try ReportArithmetic.subtract(activity.expenses, row.amount)
            }
            activityByDay[row.dayID] = activity
        }
        for (dayID, spending) in try RawReportActivityDay.spendingByDay(rows) {
            activityByDay[dayID, default: ReportDailyActivity()].spending = spending
        }
        return activityByDay
    }

    private static func buildNetWorth(range: ReportDateRange, rows: [RawNetWorthDay]) throws -> NetWorthReport {
        let rangeStartMonth = String(range.startDay.prefix(7))
        let pointStartMonth = rows.contains(where: { $0.dayID < range.startDay })
            ? ReportCalendar.shiftedMonth(rangeStartMonth, by: -1)
            : rangeStartMonth
        let pointStartDay = ReportCalendar.dayID(month: pointStartMonth, day: 1)
        var changeByMonth: [String: Int] = [:]
        for (month, monthRows) in Dictionary(grouping: rows, by: { String($0.dayID.prefix(7)) }) {
            changeByMonth[month] = try ReportArithmetic.sum(monthRows.map(\.amount))
        }
        var balance = try ReportArithmetic.sum(rows.filter { $0.dayID < pointStartDay }.map(\.amount))
        var points: [ReportValuePoint] = []
        for month in ReportCalendar.monthIDs(from: pointStartMonth, through: range.anchorMonth) {
            balance = try ReportArithmetic.add(balance, changeByMonth[month] ?? 0)
            points.append(
                ReportValuePoint(dayID: ReportCalendar.dayID(month: month, day: 1), value: balance)
            )
        }
        let first = points.first?.value ?? balance
        let latest = points.last?.value ?? balance
        return NetWorthReport(
            points: points,
            balance: latest,
            change: try ReportArithmetic.subtract(latest, first)
        )
    }

    /// The anchor month is counted whole, as Actual's monthly cash flow does
    /// (`cashFlowByDate` compares `$month <= end`); the activity read already stops at its end.
    private static func buildCashFlow(
        range: ReportDateRange,
        activityByDay: [String: ReportDailyActivity],
        filteredUncategorized: Int?
    ) throws -> CashFlowSummary {
        let activities = activityByDay
            .filter { $0.key.hasPrefix(range.anchorMonth) }
            .map(\.value)
        let income = try ReportArithmetic.sum(activities.map(\.income))
        let expenses = try ReportArithmetic.sum(activities.map(\.expenses))
        let uncategorized = try filteredUncategorized ?? ReportArithmetic.sum(activities.map(\.uncategorized))
        return CashFlowSummary(
            month: range.anchorMonth,
            income: income,
            expenses: expenses,
            net: try ReportArithmetic.subtract(income, expenses),
            uncategorized: uncategorized
        )
    }

    private static func buildMonthComparison(
        range: ReportDateRange,
        activityByDay: [String: ReportDailyActivity]
    ) throws -> MonthComparisonReport {
        let comparisonMonth = ReportCalendar.shiftedMonth(range.anchorMonth, by: -1)
        let currentDay = min(max(ReportCalendar.dayNumber(from: range.endDay), 1), 28)
        var currentCumulative = 0
        var comparisonCumulative = 0
        var currentAtComparableDay = 0
        var comparisonAtComparableDay = 0
        var points: [DailyComparisonPoint] = []

        for day in 1...28 {
            let current: Int?
            if day <= currentDay {
                currentCumulative = try ReportArithmetic.add(currentCumulative, spending(
                    in: range.anchorMonth,
                    dayBucket: day,
                    activityByDay: activityByDay
                ))
                current = currentCumulative
                currentAtComparableDay = currentCumulative
            } else {
                current = nil
            }

            comparisonCumulative = try ReportArithmetic.add(comparisonCumulative, spending(
                in: comparisonMonth,
                dayBucket: day,
                activityByDay: activityByDay
            ))
            if day == currentDay {
                comparisonAtComparableDay = comparisonCumulative
            }

            points.append(
                DailyComparisonPoint(
                    day: day,
                    current: current,
                    comparison: comparisonCumulative
                )
            )
        }

        return MonthComparisonReport(
            currentMonth: range.anchorMonth,
            comparisonMonth: comparisonMonth,
            points: points,
            variance: try ReportArithmetic.subtract(currentAtComparableDay, comparisonAtComparableDay)
        )
    }

    private static func buildBudgetOverview(
        range: ReportDateRange,
        activityByDay: [String: ReportDailyActivity],
        budgetedExpenses: Int
    ) throws -> BudgetOverviewReport {
        let currentDay = min(max(ReportCalendar.dayNumber(from: range.endDay), 1), 28)
        let daysInMonth = max(ReportCalendar.days(in: range.anchorMonth), 1)
        var actualCumulative = 0
        var actualPoints: [ReportValuePoint] = []
        for day in 1...currentDay {
            let dayID = ReportCalendar.dayID(month: range.anchorMonth, day: day)
            actualCumulative = try ReportArithmetic.add(actualCumulative, spending(
                in: range.anchorMonth,
                dayBucket: day,
                activityByDay: activityByDay
            ))
            actualPoints.append(ReportValuePoint(dayID: dayID, value: actualCumulative))
        }
        var budgetPoints: [ReportValuePoint] = []
        for day in 1...28 {
            let calendarDaysThroughBucket = day == 28 ? daysInMonth : day
            budgetPoints.append(ReportValuePoint(
                dayID: ReportCalendar.dayID(month: range.anchorMonth, day: day),
                value: try ReportArithmetic.scaled(
                    budgetedExpenses,
                    multiplier: calendarDaysThroughBucket,
                    divisor: daysInMonth
                )
            ))
        }
        let budgetedToDate = budgetPoints[currentDay - 1].value
        return BudgetOverviewReport(
            month: range.anchorMonth,
            actualPoints: actualPoints,
            budgetPoints: budgetPoints,
            actualExpenses: actualCumulative,
            budgetedExpenses: budgetedToDate,
            variance: try ReportArithmetic.subtract(actualCumulative, budgetedToDate)
        )
    }

    private static func buildThreeMonthAverage(
        range: ReportDateRange,
        activityByDay: [String: ReportDailyActivity]
    ) throws -> ThreeMonthAverageReport {
        let historyMonths = (-3 ... -1).map { ReportCalendar.shiftedMonth(range.anchorMonth, by: $0) }
        let currentDay = min(max(ReportCalendar.dayNumber(from: range.endDay), 1), 28)
        var historyCumulative = Array(repeating: 0, count: historyMonths.count)
        var currentCumulative = 0
        var currentAtComparableDay = 0
        var averageAtComparableDay = 0
        var points: [DailyComparisonPoint] = []

        for day in 1...28 {
            let current: Int?
            if day <= currentDay {
                currentCumulative = try ReportArithmetic.add(currentCumulative, spending(
                    in: range.anchorMonth,
                    dayBucket: day,
                    activityByDay: activityByDay
                ))
                current = currentCumulative
                currentAtComparableDay = currentCumulative
            } else {
                current = nil
            }

            for (index, month) in historyMonths.enumerated() {
                historyCumulative[index] = try ReportArithmetic.add(historyCumulative[index], spending(
                    in: month,
                    dayBucket: day,
                    activityByDay: activityByDay
                ))
            }
            let average = historyCumulative.isEmpty
                ? 0
                : try ReportArithmetic.scaled(
                    ReportArithmetic.sum(historyCumulative),
                    multiplier: 1,
                    divisor: historyCumulative.count
                )
            if day == currentDay {
                averageAtComparableDay = average
            }
            points.append(DailyComparisonPoint(day: day, current: current, comparison: average))
        }

        return ThreeMonthAverageReport(
            month: range.anchorMonth,
            points: points,
            currentExpenses: currentAtComparableDay,
            averageExpenses: averageAtComparableDay,
            variance: try ReportArithmetic.subtract(currentAtComparableDay, averageAtComparableDay)
        )
    }

    // Actual folds day 28 through month-end into the last of 28 buckets.
    private static func spending(
        in month: String,
        dayBucket: Int,
        activityByDay: [String: ReportDailyActivity]
    ) throws -> Int {
        let lastDay = dayBucket == 28 ? max(ReportCalendar.days(in: month), 28) : dayBucket
        var result = 0
        for day in dayBucket...lastDay {
            result = try ReportArithmetic.add(
                result,
                activityByDay[ReportCalendar.dayID(month: month, day: day)]?.spending ?? 0
            )
        }
        return result
    }

    private static func buildTransactionCalendar(
        range: ReportDateRange,
        activityDays: [RawCalendarActivityDay],
        firstWeekday: Int
    ) throws -> [TransactionCalendarMonth] {
        let displayCalendar = ReportCalendar.gregorianUTC
        var activityByDay: [String: ReportDailyActivity] = [:]
        for row in activityDays {
            var activity = activityByDay[row.dayID] ?? ReportDailyActivity()
            if row.isInflow {
                activity.income = try ReportArithmetic.add(activity.income, row.amount)
            } else if row.amount < 0 {
                activity.expenses = try ReportArithmetic.subtract(activity.expenses, row.amount)
            }
            activityByDay[row.dayID] = activity
        }

        var months: [TransactionCalendarMonth] = []
        for offset in -2...0 {
            let month = ReportCalendar.shiftedMonth(range.anchorMonth, by: offset)
            let dayCount = ReportCalendar.days(in: month)
            let days = (1...max(dayCount, 1)).map { day in
                let dayID = ReportCalendar.dayID(month: month, day: day)
                let activity = activityByDay[dayID] ?? ReportDailyActivity()
                return TransactionCalendarDay(
                    dayID: dayID,
                    day: day,
                    income: activity.income,
                    expenses: activity.expenses
                )
            }
            let firstDate = ReportCalendar.date(fromMonthID: month) ?? .distantPast
            let weekday = displayCalendar.component(.weekday, from: firstDate)
            let leadingBlankCount = (weekday - 1 - firstWeekday + 7) % 7
            months.append(TransactionCalendarMonth(
                month: month,
                leadingBlankCount: leadingBlankCount,
                days: days,
                income: try ReportArithmetic.sum(days.map(\.income)),
                expenses: try ReportArithmetic.sum(days.map(\.expenses))
            ))
        }
        return months
    }
}
