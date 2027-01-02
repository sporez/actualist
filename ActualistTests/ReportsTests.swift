import Foundation
import GRDB
import SwiftUI
import Synchronization
import Testing
@testable import Actualist

@MainActor
@Suite("Reports")
struct ReportsTests {
    @Test func dashboardRangeUsesSixCalendarMonthsAndDateOnlyBoundaries() throws {
        let date = try #require(
            ReportCalendar.gregorianLocal.date(
                from: DateComponents(year: 2026, month: 7, day: 16, hour: 12)
            )
        )
        let range = ReportDateRange.dashboard(through: date)

        #expect(range.anchorMonth == "2026-07")
        #expect(range.startDay == "2026-02-01")
        #expect(range.endDay == "2026-07-16")
        #expect(ReportCalendar.days(in: "2024-02") == 29)
        #expect(ReportCalendar.days(in: "2025-02") == 28)
        #expect(ReportCalendar.days(in: "2026-04") == 30)
        #expect(ReportCalendar.days(in: "2026-07") == 31)
        #expect(ReportCalendar.shiftedMonth("2026-01", by: -1) == "2025-12")
    }

    @Test func localReportsRespectActualTransactionSemantics() async throws {
        let database = try await TestDatabaseFixtures.openedDatabase(at: makeReportsFixture())
        let snapshot = try await ReportDashboardSQL.fetchReportsDashboard(range: reportRange, in: database)

        #expect(snapshot.netWorth.balance == 1_545_799)
        #expect(snapshot.netWorth.change == 1_425_799)
        #expect(snapshot.netWorth.points.count == 7)
        #expect(snapshot.netWorth.points.first?.dayID == "2026-01-01")
        #expect(snapshot.netWorth.points.last?.dayID == "2026-07-01")

        // The anchor month is counted whole, rows dated after the 16th included.
        #expect(snapshot.cashFlow.income == 603_499)
        #expect(snapshot.cashFlow.expenses == 17_700)
        #expect(snapshot.cashFlow.net == 585_799)
        #expect(snapshot.cashFlow.uncategorized == 800)

        #expect(snapshot.monthComparison.comparisonMonth == "2026-06")
        #expect(snapshot.monthComparison.variance == -9_800)
        #expect(snapshot.monthComparison.points.count == 28)
        #expect(snapshot.monthComparison.points[15].current == 20_200)
        #expect(snapshot.monthComparison.points[16].current == nil)
        #expect(snapshot.monthComparison.points.last?.comparison == 30_000)

        #expect(snapshot.budgetOverview.budgetedExpenses == 30_968)
        #expect(snapshot.budgetOverview.actualExpenses == 20_200)
        #expect(snapshot.budgetOverview.variance == -10_768)
        #expect(snapshot.budgetOverview.budgetPoints.count == 28)
        #expect(snapshot.budgetOverview.budgetPoints.last?.value == 60_000)
        #expect(snapshot.budgetOverview.actualPoints.count == 16)

        #expect(snapshot.threeMonthAverage.currentExpenses == 20_200)
        #expect(snapshot.threeMonthAverage.averageExpenses == 20_000)
        #expect(snapshot.threeMonthAverage.variance == 200)
        #expect(snapshot.threeMonthAverage.points.count == 28)
        #expect(snapshot.threeMonthAverage.points[15].current == 20_200)
        #expect(snapshot.threeMonthAverage.points[16].current == nil)
        #expect(snapshot.threeMonthAverage.points.last?.comparison == 20_000)

        #expect(snapshot.transactionCalendar.map(\.month) == ["2026-05", "2026-06", "2026-07"])
        #expect(snapshot.transactionCalendar[0].income == 300_000)
        #expect(snapshot.transactionCalendar[0].expenses == 20_000)
        #expect(snapshot.transactionCalendar[1].income == 405_000)
        #expect(snapshot.transactionCalendar[1].expenses == 35_000)
        #expect(snapshot.transactionCalendar[2].income == 603_499)
        #expect(snapshot.transactionCalendar[2].expenses == 17_700)
        #expect(snapshot.transactionCalendar[2].days.count == 31)
        #expect(snapshot.transactionCalendar[2].days[19].income == 99_999)
        #expect(snapshot.calendarTransfers == .nonTransfers)
    }

    @Test func cashFlowAndCalendarDetailsStartFromTheirCardsNumbers() async throws {
        let database = try await TestDatabaseFixtures.openedDatabase(at: makeReportsFixture())
        let snapshot = try await ReportDashboardSQL.fetchReportsDashboard(range: reportRange, in: database)

        let cashFlow = try await ReportExplorerSQL.fetchReportExplorer(query: ReportExplorerQuery(
            metric: .cashFlow,
            startDay: "2026-07-01",
            endDay: reportRange.endDay,
            interval: ReportCardKind.cashFlow.explorerDefaultInterval,
            filters: ReportCardKind.cashFlow.explorerDefaultFilters(calendarTransfers: snapshot.calendarTransfers)
        ), in: database)
        #expect(cashFlow.totals.income == snapshot.cashFlow.income)
        #expect(cashFlow.totals.expenses == snapshot.cashFlow.expenses)

        let calendarMonth = try #require(snapshot.transactionCalendar.last)
        let calendar = try await ReportExplorerSQL.fetchReportExplorer(query: ReportExplorerQuery(
            metric: .cashFlow,
            startDay: "2026-07-01",
            endDay: "2026-07-31",
            interval: .month,
            filters: ReportCardKind.transactionCalendar.explorerDefaultFilters(
                calendarTransfers: snapshot.calendarTransfers
            )
        ), in: database)
        #expect(calendar.totals.income == calendarMonth.income)
        #expect(calendar.totals.expenses == calendarMonth.expenses)
    }

    @Test func monthlyCashFlowCountsTheWholeLastMonthButDailyStopsAtTheEndDay() async throws {
        let database = try await TestDatabaseFixtures.openedDatabase(at: makeReportsFixture())
        let filters = ReportCardKind.cashFlow.explorerDefaultFilters(calendarTransfers: .all)

        // The fixture has a row dated 2026-07-20, after the 16th.
        let monthly = try await ReportExplorerSQL.fetchReportExplorer(query: ReportExplorerQuery(
            metric: .cashFlow, startDay: "2026-07-01", endDay: "2026-07-16", interval: .month, filters: filters
        ), in: database)
        #expect(monthly.totals.income == 603_499)
        #expect(monthly.totals.expenses == 17_700)
        #expect(monthly.points.last?.period.endDay == "2026-07-31")
        let request = try #require(monthly.drilldown.request)
        let lastDay = try #require(TransactionQueryDay(rawValue: "2026-07-31"))
        #expect(request.query.conditions.contains(.date(TransactionQueryDateCondition(operation: .isOnOrBefore, day: lastDay))))

        let daily = try await ReportExplorerSQL.fetchReportExplorer(query: ReportExplorerQuery(
            metric: .cashFlow, startDay: "2026-07-01", endDay: "2026-07-16", interval: .day, filters: filters
        ), in: database)
        #expect(daily.totals.income == 503_500)
        #expect(daily.totals.expenses == 13_700)
    }

    @Test func calendarCardFiltersUseTheTransferLinkAndCashFlowUsesThePayee() async throws {
        let database = try await TestDatabaseFixtures.openedDatabase(at: makeReportsFixture())
        let snapshot = try await ReportDashboardSQL.fetchReportsDashboard(range: reportRange, in: database)
        #expect(snapshot.calendarTransfers == .nonTransfers)

        func conditions(_ filters: ReportExplorerFilters) async throws -> [TransactionQueryCondition] {
            let explorer = try await ReportExplorerSQL.fetchReportExplorer(query: ReportExplorerQuery(
                metric: .cashFlow, startDay: "2026-07-01", endDay: "2026-07-16", interval: .day, filters: filters
            ), in: database)
            return try #require(explorer.drilldown.request).query.conditions
        }
        let calendar = try await conditions(ReportCardKind.transactionCalendar.explorerDefaultFilters(
            calendarTransfers: snapshot.calendarTransfers
        ))
        #expect(calendar.contains(.transfer(false)))
        #expect(!calendar.contains(.transferPayee(false)))
        let cashFlow = try await conditions(ReportCardKind.cashFlow.explorerDefaultFilters(
            calendarTransfers: snapshot.calendarTransfers
        ))
        #expect(cashFlow.contains(.transferPayee(false)))
        #expect(!cashFlow.contains(.transfer(false)))
    }

    @Test func expenseCategoryInAnIncomeGroupCountsAsSpendingAndBudget() async throws {
        let url = try makeReportsFixture(extraSQL: """
            INSERT INTO categories VALUES ('side', 'Side', 'income-group', 0, 0, 0);
            INSERT INTO zero_budgets VALUES (202607, 'side', 7000, 0);
            INSERT INTO transactions VALUES ('side-spend', 'checking', 20260710, -2500, 'side', NULL, 0, NULL, 0, NULL);
            """)
        let database = try await TestDatabaseFixtures.openedDatabase(at: url)
        let snapshot = try await ReportDashboardSQL.fetchReportsDashboard(range: reportRange, in: database)

        // Actual reads is_income from the category itself, not its group.
        #expect(snapshot.budgetOverview.actualExpenses == 22_700)
        #expect(snapshot.budgetOverview.budgetPoints.last?.value == 67_000)
        let explorer = try await ReportExplorerSQL.fetchReportExplorer(query: ReportExplorerQuery(
            metric: .spending, startDay: "2026-07-01", endDay: "2026-07-16", interval: .day
        ), in: database)
        #expect(explorer.totals.expenses == 22_700)
        #expect(explorer.filterCatalog.categories.first { $0.id == "side" }?.isIncome == false)
    }

    @Test func everyCardCountsItsOwnRememberedFilters() async throws {
        let database = try await TestDatabaseFixtures.openedDatabase(at: makeReportsFixture(extraSQL: """
            INSERT INTO transactions VALUES ('may-to-brokerage', 'checking', 20260531, -1000, 'offbudget-transfer', 'offbudget-payee', 0, NULL, 0, 'jun-from-checking');
            INSERT INTO transactions VALUES ('jun-from-checking', 'brokerage', 20260602, 1000, NULL, 'checking-transfer', 0, NULL, 0, 'may-to-brokerage');
            INSERT INTO transactions VALUES ('jun-savings', 'savings', 20260610, -700, 'groceries', NULL, 0, NULL, 0, NULL);
            INSERT INTO transactions VALUES ('jul-savings', 'savings', 20260710, -1500, 'groceries', NULL, 0, NULL, 0, NULL);
            """))
        let snapshot = try await ReportDashboardSQL.fetchReportsDashboard(range: reportRange, rememberedFilters: [
            .netWorth: remembered(.netWorth) { $0.accounts = .only(["checking", "savings", "closed"]) },
            .cashFlow: remembered(.cashFlow) {
                $0.accounts = .only(["checking"])
                $0.transfers = .all
            },
            .monthComparison: remembered(.monthComparison) { $0.accounts = .only(["savings"]) },
            .budgetOverview: remembered(.budgetOverview) {
                $0.accounts = .only(["checking"])
                $0.categories = .only(["groceries"])
                $0.includesUncategorized = false
            },
            .threeMonthAverage: remembered(.threeMonthAverage) {
                $0.categories = .only(["groceries"])
                $0.includesUncategorized = false
            },
            .transactionCalendar: remembered(.transactionCalendar) {
                $0.includesOffBudget = false
                $0.transfers = .all
            },
        ], in: database)
        #expect(snapshot.filteredCards == Set(ReportCardKind.allCases))

        // Without the brokerage a transfer to it leaves in May. With both accounts it stays level until June.
        #expect(snapshot.netWorth.points.map(\.value) == [120_000, 120_000, 120_000, 310_000, 589_000, 958_300, 1_532_599])
        #expect(snapshot.netWorth.balance == 1_532_599)
        #expect(snapshot.netWorth.change == 1_412_599)

        // Transfers count as expenses here, yet are not uncategorized spending.
        #expect(snapshot.cashFlow.income == 603_499)
        #expect(snapshot.cashFlow.expenses == 32_700)
        #expect(snapshot.cashFlow.net == 570_799)
        #expect(snapshot.cashFlow.uncategorized == 800)

        #expect(snapshot.monthComparison.points[15].current == -3_500)
        #expect(snapshot.monthComparison.points[15].comparison == 700)
        #expect(snapshot.monthComparison.points.last?.comparison == -4_300)
        #expect(snapshot.monthComparison.variance == -4_200)

        // The account narrows spending, the category both sides.
        #expect(snapshot.budgetOverview.actualPoints.last?.value == 9_000)
        #expect(snapshot.budgetOverview.budgetPoints.last?.value == 50_000)
        #expect(snapshot.budgetOverview.budgetedExpenses == 25_806)
        #expect(snapshot.budgetOverview.variance == -16_806)

        #expect(snapshot.threeMonthAverage.points[15].current == 10_500)
        #expect(snapshot.threeMonthAverage.averageExpenses == 20_233)
        #expect(snapshot.threeMonthAverage.variance == -9_733)

        #expect(snapshot.transactionCalendar.map(\.income) == [300_000, 405_000, 608_499])
        #expect(snapshot.transactionCalendar.map(\.expenses) == [21_000, 35_700, 34_200])
        #expect(snapshot.transactionCalendar[2].days[3].income == 5_000)
        #expect(snapshot.transactionCalendar[2].days[4].income == 0)
        #expect(snapshot.transactionCalendar[2].days[4].expenses == 10_000)
    }

    @Test func aCardWithoutFiltersOfItsOwnKeepsItsNumbers() async throws {
        let database = try await TestDatabaseFixtures.openedDatabase(at: makeReportsFixture())
        let plain = try await ReportDashboardSQL.fetchReportsDashboard(range: reportRange, in: database)
        let snapshot = try await ReportDashboardSQL.fetchReportsDashboard(range: reportRange, rememberedFilters: [
            // Everything chosen was deleted, so the card decides again.
            .netWorth: remembered(.netWorth) { $0.accounts = .only(["gone"]) },
            // No account at all is a choice. It empties this card, not the screen it is changed back on.
            .cashFlow: remembered(.cashFlow) { $0.accounts = .only([]) },
            .budgetOverview: remembered(.budgetOverview) { _ in },
        ], in: database)

        #expect(snapshot.filteredCards == Set([ReportCardKind.cashFlow]))
        #expect(snapshot.cashFlow.income == 0)
        #expect(snapshot.cashFlow.expenses == 0)
        #expect(snapshot.cashFlow.uncategorized == 0)
        #expect(snapshot.hasData)
        #expect(snapshot.netWorth == plain.netWorth)
        #expect(snapshot.monthComparison == plain.monthComparison)
        #expect(snapshot.budgetOverview == plain.budgetOverview)
        #expect(snapshot.threeMonthAverage == plain.threeMonthAverage)
        #expect(snapshot.transactionCalendar == plain.transactionCalendar)
    }

    @Test func storeCachesReportsAndInvalidatesThemExplicitly() async throws {
        let database = try await TestDatabaseFixtures.openedDatabase(at: makeReportsFixture())
        let store = LocalFirstActualStore()
        store.installTestSession(database: database, budgetID: "budget")

        let fixtures = LocalFirstActualStoreTests()
        let reader = store.reports
        let range = reportRange
        let variants = [
            ReportDateRange(anchorMonth: "2026-06", startDay: range.startDay, endDay: range.endDay),
            ReportDateRange(anchorMonth: range.anchorMonth, startDay: "2026-03-01", endDay: range.endDay),
            ReportDateRange(anchorMonth: range.anchorMonth, startDay: range.startDay, endDay: "2026-07-17")
        ]
        #expect(reader.cachedReportsDashboard(budgetID: "budget", range: range) == nil)
        let independent = try await fixtures.parkedRead(.reportsDashboard, on: store, read: {
            try await reader.refreshReportsDashboard(budgetID: "budget", range: range)
        }, whileParked: {
            for variant in variants {
                _ = try await reader.refreshReportsDashboard(budgetID: "budget", range: variant)
            }
        })
        let loaded = try independent.get()
        #expect(reader.cachedReportsDashboard(budgetID: "budget", range: range) == loaded)
        #expect(reader.cachedDashboardCount == 4)
        for variant in variants {
            #expect(reader.cachedReportsDashboard(budgetID: "budget", range: variant)?.range == variant)
        }

        let queue = await database.queue
        let older = try await fixtures.parkedRead(.reportsDashboard, on: store, read: {
            try await reader.refreshReportsDashboard(budgetID: "budget", range: range)
        }, whileParked: {
            try await queue.write { db in try db.execute(sql: "UPDATE transactions SET amount = -1234 WHERE id = 'jul-grocery'") }
            _ = try await reader.refreshReportsDashboard(budgetID: "budget", range: range)
        })
        let latest = try await ReportDashboardSQL.fetchReportsDashboard(range: range, in: database)
        #expect(try older.get() != latest)
        #expect(reader.cachedReportsDashboard(budgetID: "budget", range: range) == latest)

        let invalidated = try await fixtures.parkedRead(.reportsDashboard, on: store, read: {
            try await reader.refreshReportsDashboard(budgetID: "budget", range: range)
        }, whileParked: { reader.invalidateReports(budgetID: "budget") })
        #expect(try invalidated.get() == latest)
        #expect(reader.cachedDashboardCount == 0)
        let emptyRange = ReportDateRange(anchorMonth: "2024-06", startDay: "2024-01-01", endDay: "2024-06-01")
        let empty = try await reader.refreshReportsDashboard(budgetID: "budget", range: emptyRange)
        #expect(!empty.hasData)
        #expect(reader.cachedReportsDashboard(budgetID: "budget", range: emptyRange) == empty)
    }

    @Test(arguments: CancellationTestCase.allCases)
    func cancelledInitialReportLoadDoesNotShowAnError(_ kind: CancellationTestCase) async throws {
        let model = ReportsViewModel()
        await model.load(budgetID: "budget", repository: FakeReportsRepository(cached: nil, error: kind.error),
                         privacyModeEnabled: false, now: try reportNow())
        #expect(!model.isLoading)
        #expect(model.errorMessage == nil)
        #expect(model.snapshot == nil)
    }

    @Test func viewModelUsesCacheThenReadsSQLiteOnceWithoutRemoteWork() async throws {
        let cached = makeSnapshot(netWorth: 100_000)
        let local = makeSnapshot(netWorth: 110_000)
        let repository = FakeReportsRepository(cached: cached, refreshed: [local])
        let viewModel = ReportsViewModel()

        await viewModel.load(
            budgetID: "budget",
            repository: repository,
            privacyModeEnabled: false,
            now: try reportNow()
        )

        #expect(repository.refreshCount == 1)
        #expect(viewModel.snapshot == local)
        #expect(viewModel.displaySnapshot == local)
        #expect(viewModel.errorMessage == nil)
        #expect(!viewModel.isLoading)
        #expect(!viewModel.isRefreshing)
    }

    @Test func viewModelKeepsCachedReportsWhenLocalReadFails() async throws {
        let cached = makeSnapshot(netWorth: 100_000)
        let repository = FakeReportsRepository(cached: cached, error: ReportsTestError.failed)
        let viewModel = ReportsViewModel()

        await viewModel.load(
            budgetID: "budget",
            repository: repository,
            privacyModeEnabled: false,
            now: try reportNow()
        )

        #expect(viewModel.snapshot == cached)
        #expect(viewModel.displaySnapshot == cached)
        #expect(viewModel.errorMessage == nil)
        #expect(!viewModel.isLoading)
    }

    @Test func emptySnapshotIsPublishedAsAnEmptyReportState() async throws {
        let empty = makeSnapshot(netWorth: 0, hasData: false)
        let repository = FakeReportsRepository(cached: nil, refreshed: [empty, empty])
        let viewModel = ReportsViewModel()

        await viewModel.load(
            budgetID: "budget",
            repository: repository,
            privacyModeEnabled: false,
            now: try reportNow()
        )

        #expect(viewModel.displaySnapshot?.hasData == false)
        #expect(viewModel.errorMessage == nil)
        #expect(!viewModel.isLoading)
    }

    @Test func dashboardRendersAllCardsAtPhoneWidthInAccessibilityModes() async throws {
        let raw = makeSnapshot(netWorth: 123_456)
        let repository = FakeReportsRepository(cached: nil, refreshed: [raw, raw])
        let viewModel = ReportsViewModel()
        await viewModel.load(
            budgetID: "budget",
            repository: repository,
            privacyModeEnabled: true,
            now: try reportNow()
        )
        let snapshot = try #require(viewModel.displaySnapshot)
        let content = ReportsDashboardContent(
            snapshot: snapshot,
            viewModel: viewModel,
            reportCardOrder: Array(ReportCardOrderPreference.defaultOrder.reversed())
        )
            .frame(width: 390)
            .padding(14)
            .background(ActualistTheme.background)
            .environment(\.actualistDensity, .compact)
            .environment(\.dynamicTypeSize, .accessibility2)
            .transaction { $0.disablesAnimations = true }
            .preferredColorScheme(.dark)
        let renderer = ImageRenderer(content: content)
        renderer.proposedSize = ProposedViewSize(width: 418, height: nil)

        let image = try #require(renderer.uiImage)
        #expect(image.size.width == 418)
        #expect(image.size.height > 1_000)
    }

    @Test func privacyModeSanitizesChartsLabelsAndAccessibilityInputs() async throws {
        let raw = makeSnapshot(netWorth: 123_456)
        let repository = FakeReportsRepository(cached: nil, refreshed: [raw, raw])
        let viewModel = ReportsViewModel()

        await viewModel.load(
            budgetID: "budget",
            repository: repository,
            privacyModeEnabled: true,
            now: try reportNow()
        )

        let privateSnapshot = try #require(viewModel.displaySnapshot)
        #expect(privateSnapshot != raw)
        #expect(privateSnapshot.netWorth.balance != raw.netWorth.balance)
        #expect(privateSnapshot.cashFlow.income != raw.cashFlow.income)
        #expect(privateSnapshot.transactionCalendar[0].days[1].income == 0)
        #expect(!viewModel.netWorthAccessibility.contains("1234.56"))

        viewModel.updatePrivacyMode(false)
        #expect(viewModel.displaySnapshot == raw)
    }

    @Test func reportTonesUseMoneyMeaningNotRawSignAlone() async throws {
        let raw = makeSnapshot(netWorth: 100_000)
        let repository = FakeReportsRepository(cached: nil, refreshed: [raw, raw])
        let viewModel = ReportsViewModel()
        await viewModel.load(
            budgetID: "budget",
            repository: repository,
            privacyModeEnabled: false,
            now: try reportNow()
        )

        #expect(viewModel.cashFlowTone == .positive)
        #expect(viewModel.monthComparisonTone == .danger)
        #expect(viewModel.budgetOverviewTone == .positive)
        #expect(viewModel.threeMonthAverageTone == .danger)
    }

    @Test func longHistoryAggregateCompletesWithoutPerDayQueries() async throws {
        let url = try makeReportsFixture(extraTransactionCount: 5_000)
        let database = try await TestDatabaseFixtures.openedDatabase(at: url)
        let transactionQueries = Mutex(0)
        let queue = await database.queue
        try await queue.read { db in
            db.trace { event in
                if case .statement(let statement) = event,
                   statement.sql.lowercased().contains("from transactions") {
                    transactionQueries.withLock { $0 += 1 }
                }
            }
        }

        let snapshot = try await ReportDashboardSQL.fetchReportsDashboard(range: reportRange, in: database)

        #expect(snapshot.netWorth.points.count == 7)
        let queryCount = transactionQueries.withLock { $0 }
        // Six months of history must use a bounded set of aggregate reads,
        // not one query per day. Wall time varies with unrelated test work.
        #expect(queryCount > 0)
        #expect(queryCount <= 6)
    }

    @Test func reportArithmeticOverflowFailsAsInvalidRemoteData() async throws {
        let url = try makeReportsFixture(extraSQL: """
            INSERT INTO transactions VALUES (
                'overflow-max', 'checking', 20260201, \(Int.max),
                'salary', NULL, 0, NULL, 0, NULL
            );
            INSERT INTO transactions VALUES (
                'overflow-one', 'checking', 20260301, 1,
                'salary', NULL, 0, NULL, 0, NULL
            );
            """)
        let database = try await TestDatabaseFixtures.openedDatabase(at: url)

        await #expect(throws: LocalFirstError.numericValueOutOfRange) {
            _ = try await ReportDashboardSQL.fetchReportsDashboard(range: reportRange, in: database)
        }
    }

    @Test func reportPresentationHandlesMinimumIntegerAmounts() {
        let viewModel = ReportsViewModel()

        #expect(viewModel.calendarIntensity(Int.min) == 0)
    }

    @Test func monthlySpendingReportsFoldTheEndOfMonthIntoActualsDay28Bucket() async throws {
        let database = try await TestDatabaseFixtures.openedDatabase(at: makeReportsFixture())
        let range = ReportDateRange(
            anchorMonth: "2026-07",
            startDay: "2026-02-01",
            endDay: "2026-07-31"
        )

        let snapshot = try await ReportDashboardSQL.fetchReportsDashboard(range: range, in: database)

        #expect(snapshot.monthComparison.points.count == 28)
        #expect(snapshot.monthComparison.points.last?.current == 24_200)
        #expect(snapshot.budgetOverview.actualPoints.count == 28)
        #expect(snapshot.budgetOverview.actualPoints.last?.dayID == "2026-07-28")
        #expect(snapshot.budgetOverview.actualPoints.last?.value == 24_200)
        #expect(snapshot.budgetOverview.budgetedExpenses == 60_000)
        #expect(snapshot.threeMonthAverage.points.count == 28)
        #expect(snapshot.threeMonthAverage.points.last?.current == 24_200)
    }

    @Test func budgetedExpensesCountOnlyLiveExpenseCategoryBudgets() async throws {
        let url = try makeReportsFixture(extraSQL: """
            UPDATE zero_budgets SET amount = 99900 WHERE category = 'salary';
            UPDATE zero_budgets SET amount = 5000 WHERE category = 'deleted-category';
            INSERT INTO categories VALUES ('old-category', 'Old', 'expense-group', 0, 0, 1);
            INSERT INTO category_mapping VALUES ('old-category', 'groceries');
            INSERT INTO zero_budgets VALUES (202607, 'old-category', 7000, 0);
            INSERT INTO categories VALUES ('null-tombstone', 'Null Tombstone', 'expense-group', 0, 0, NULL);
            INSERT INTO zero_budgets VALUES (202607, 'null-tombstone', 300, 0);
            """)
        let database = try await TestDatabaseFixtures.openedDatabase(at: url)
        let snapshot = try await ReportDashboardSQL.fetchReportsDashboard(range: ReportDateRange(
            anchorMonth: "2026-07",
            startDay: "2026-02-01",
            endDay: "2026-07-31"
        ), in: database)

        // groceries 50,000 + hidden-expense 10,000 (envelope keeps hidden) + live NULL-tombstone 300.
        #expect(snapshot.budgetOverview.budgetedExpenses == 60_300)
    }

    @Test func trackingBudgetedExpensesIncludeHiddenAndExcludeIncomeCategories() async throws {
        let url = try makeReportsFixture(extraSQL: """
            CREATE TABLE preferences (id TEXT PRIMARY KEY, value TEXT);
            INSERT INTO preferences VALUES ('budgetType', 'tracking');
            CREATE TABLE reflect_budgets (month INTEGER, category TEXT, amount INTEGER, carryover INTEGER);
            INSERT INTO reflect_budgets VALUES (202607, 'groceries', 50000, 0);
            INSERT INTO reflect_budgets VALUES (202607, 'hidden-expense', 10000, 0);
            INSERT INTO reflect_budgets VALUES (202607, 'salary', 99900, 0);
            """)
        let database = try await TestDatabaseFixtures.openedDatabase(at: url)
        let snapshot = try await ReportDashboardSQL.fetchReportsDashboard(range: ReportDateRange(
            anchorMonth: "2026-07",
            startDay: "2026-02-01",
            endDay: "2026-07-31"
        ), in: database)

        // Actual's getSpendingBudgetFilters: every non-income category, hidden or not.
        #expect(snapshot.budgetOverview.budgetedExpenses == 60_000)
    }

    @Test(arguments: [
        (nil as String?, [5, 1, 3]),
        ("0", [5, 1, 3]),
        ("1", [4, 0, 2]),
        ("6", [6, 2, 4]),
        ("9", [5, 1, 3]),
        ("-1", [5, 1, 3]),
        (" 2x", [3, 6, 1]),
        ("monday", [5, 1, 3])
    ])
    func calendarWeeksStartOnTheSyncedFirstDayOfWeek(preference: String?, leadingBlanks: [Int]) async throws {
        let rows = preference.map { "INSERT INTO preferences VALUES ('firstDayOfWeekIdx', '\($0)');" } ?? ""
        let url = try makeReportsFixture(extraSQL: "CREATE TABLE preferences (id TEXT PRIMARY KEY, value TEXT); \(rows)")
        let database = try await TestDatabaseFixtures.openedDatabase(at: url)
        let snapshot = try await ReportDashboardSQL.fetchReportsDashboard(range: reportRange, in: database)

        #expect(snapshot.transactionCalendar.map(\.leadingBlankCount) == leadingBlanks)
        let index = ReportCalendar.firstWeekdayIndex(preference: preference)
        #expect(snapshot.calendarFirstWeekdayIndex == index)

        let viewModel = ReportsViewModel()
        await viewModel.load(
            budgetID: "budget",
            repository: FakeReportsRepository(cached: nil, refreshed: [snapshot, snapshot]),
            privacyModeEnabled: true,
            now: try reportNow()
        )
        let base = ReportCalendar.gregorianUTC.veryShortStandaloneWeekdaySymbols
        #expect(viewModel.weekdaySymbols == Array(base[index...] + base[..<index]))
    }

    private func remembered(
        _ card: ReportCardKind, _ change: (inout ReportExplorerFilters) -> Void
    ) -> RememberedReportFilters {
        let defaults = card.explorerDefaultFilters(calendarTransfers: .nonTransfers)
        var filters = defaults
        change(&filters)
        return RememberedReportFilters(filters, defaults: defaults)
    }

    private var reportRange: ReportDateRange {
        ReportDateRange(anchorMonth: "2026-07", startDay: "2026-02-01", endDay: "2026-07-16")
    }

    private func reportNow() throws -> Date {
        try #require(
            ReportCalendar.gregorianLocal.date(
                from: DateComponents(year: 2026, month: 7, day: 16, hour: 12)
            )
        )
    }

    private func makeReportsFixture(
        extraTransactionCount: Int = 0,
        extraSQL: String = ""
    ) throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "ActualistReportsTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appending(path: "db.sqlite")
        let queue = try DatabaseQueue(path: url.path)
        try queue.write { db in
            try db.execute(sql: """
                CREATE TABLE accounts (
                    id TEXT PRIMARY KEY,
                    name TEXT NOT NULL,
                    offbudget INTEGER,
                    closed INTEGER,
                    tombstone INTEGER
                );
                CREATE TABLE category_groups (
                    id TEXT PRIMARY KEY,
                    name TEXT NOT NULL,
                    is_income INTEGER,
                    hidden INTEGER,
                    tombstone INTEGER
                );
                CREATE TABLE categories (
                    id TEXT PRIMARY KEY,
                    name TEXT NOT NULL,
                    cat_group TEXT,
                    is_income INTEGER,
                    hidden INTEGER,
                    tombstone INTEGER
                );
                CREATE TABLE category_mapping (
                    id TEXT PRIMARY KEY,
                    transferId TEXT
                );
                CREATE TABLE payees (
                    id TEXT PRIMARY KEY,
                    name TEXT,
                    transfer_acct TEXT
                );
                CREATE TABLE zero_budgets (
                    month INTEGER,
                    category TEXT,
                    amount INTEGER,
                    carryover INTEGER
                );
                CREATE TABLE transactions (
                    id TEXT PRIMARY KEY,
                    acct TEXT,
                    date INTEGER,
                    amount INTEGER,
                    category TEXT,
                    description TEXT,
                    tombstone INTEGER,
                    parent_id TEXT,
                    isParent INTEGER,
                    transferred_id TEXT
                );
                CREATE TABLE dashboard (
                    id TEXT PRIMARY KEY,
                    type TEXT,
                    width INTEGER,
                    height INTEGER,
                    x INTEGER,
                    y INTEGER,
                    meta TEXT,
                    tombstone INTEGER
                );

                INSERT INTO accounts VALUES ('checking', 'Checking', 0, 0, 0);
                INSERT INTO accounts VALUES ('savings', 'Savings', 0, 0, 0);
                INSERT INTO accounts VALUES ('brokerage', 'Brokerage', 1, 0, 0);
                INSERT INTO accounts VALUES ('closed', 'Closed Account', 0, 1, 0);
                INSERT INTO accounts VALUES ('deleted', 'Deleted Account', 0, 0, 1);

                INSERT INTO category_groups VALUES ('income-group', 'Income', 1, 0, 0);
                INSERT INTO category_groups VALUES ('expense-group', 'Expenses', 0, 0, 0);
                INSERT INTO categories VALUES ('salary', 'Salary', 'income-group', 1, 0, 0);
                INSERT INTO categories VALUES ('groceries', 'Groceries', 'expense-group', 0, 0, 0);
                INSERT INTO categories VALUES ('hidden-expense', 'Hidden Expense', 'expense-group', 0, 1, 0);
                INSERT INTO categories VALUES ('offbudget-transfer', 'Off-Budget Transfer', 'expense-group', 0, 0, 0);
                INSERT INTO categories VALUES ('deleted-category', 'Deleted Category', 'expense-group', 0, 0, 1);
                INSERT INTO category_mapping VALUES ('offbudget-transfer', 'offbudget-transfer');

                INSERT INTO payees VALUES ('same-transfer', 'Savings', 'savings');
                INSERT INTO payees VALUES ('checking-transfer', 'Checking', 'checking');
                INSERT INTO payees VALUES ('offbudget-payee', 'Brokerage', 'brokerage');

                INSERT INTO zero_budgets VALUES (202607, 'salary', 0, 0);
                INSERT INTO zero_budgets VALUES (202607, 'groceries', 50000, 0);
                INSERT INTO zero_budgets VALUES (202607, 'hidden-expense', 10000, 0);
                INSERT INTO zero_budgets VALUES (202607, 'deleted-category', 0, 0);

                INSERT INTO dashboard VALUES (
                    'calendar-widget', 'calendar-card', 8, 4, 0, 8,
                    '{"conditions":[{"field":"transfer","op":"is","value":false}],"conditionsOp":"and"}',
                    0
                );

                INSERT INTO transactions VALUES ('start-checking', 'checking', 20260101, 100000, NULL, NULL, 0, NULL, 0, NULL);
                INSERT INTO transactions VALUES ('start-closed', 'closed', 20260101, 20000, NULL, NULL, 0, NULL, 0, NULL);

                INSERT INTO transactions VALUES ('apr-income', 'checking', 20260401, 200000, 'salary', NULL, 0, NULL, 0, NULL);
                INSERT INTO transactions VALUES ('apr-expense', 'checking', 20260405, -10000, 'groceries', NULL, 0, NULL, 0, NULL);
                INSERT INTO transactions VALUES ('may-income', 'checking', 20260501, 300000, 'salary', NULL, 0, NULL, 0, NULL);
                INSERT INTO transactions VALUES ('may-expense', 'checking', 20260505, -20000, 'groceries', NULL, 0, NULL, 0, NULL);
                INSERT INTO transactions VALUES ('jun-income', 'checking', 20260601, 400000, 'salary', NULL, 0, NULL, 0, NULL);
                INSERT INTO transactions VALUES ('jun-expense', 'checking', 20260605, -30000, 'groceries', NULL, 0, NULL, 0, NULL);
                INSERT INTO transactions VALUES ('jun-unpaired-transfer-in', 'savings', 20260625, 5000, NULL, 'same-transfer', 0, NULL, 0, NULL);
                INSERT INTO transactions VALUES ('jun-unpaired-transfer-out', 'checking', 20260626, -5000, NULL, 'same-transfer', 0, NULL, 0, NULL);

                INSERT INTO transactions VALUES ('jul-income', 'checking', 20260701, 500000, 'salary', NULL, 0, NULL, 0, NULL);
                INSERT INTO transactions VALUES ('jul-grocery', 'checking', 20260702, -10000, 'groceries', NULL, 0, NULL, 0, NULL);
                INSERT INTO transactions VALUES ('jul-refund', 'checking', 20260703, 2000, 'groceries', NULL, 0, NULL, 0, NULL);
                INSERT INTO transactions VALUES ('same-transfer-out', 'checking', 20260704, -5000, NULL, 'same-transfer', 0, NULL, 0, 'same-transfer-in');
                INSERT INTO transactions VALUES ('same-transfer-in', 'savings', 20260704, 5000, NULL, 'checking-transfer', 0, NULL, 0, 'same-transfer-out');
                INSERT INTO transactions VALUES ('offbudget-transfer-out', 'checking', 20260705, -10000, 'offbudget-transfer', 'offbudget-payee', 0, NULL, 0, 'offbudget-transfer-in');
                INSERT INTO transactions VALUES ('offbudget-transfer-in', 'brokerage', 20260705, 10000, NULL, NULL, 0, NULL, 0, 'offbudget-transfer-out');

                INSERT INTO transactions VALUES ('split-parent', 'checking', 20260706, -3000, NULL, NULL, 0, NULL, 1, NULL);
                INSERT INTO transactions VALUES ('split-grocery', 'checking', 20260706, -1000, 'groceries', NULL, 0, 'split-parent', 0, NULL);
                INSERT INTO transactions VALUES ('split-hidden', 'checking', 20260706, -2000, 'hidden-expense', NULL, 0, 'split-parent', 0, NULL);

                INSERT INTO transactions VALUES ('uncategorized', 'checking', 20260707, -700, NULL, NULL, 0, NULL, 0, NULL);
                INSERT INTO transactions VALUES ('uncategorized-inflow', 'checking', 20260707, 1500, NULL, NULL, 0, NULL, 0, NULL);
                INSERT INTO transactions VALUES ('tombstoned', 'checking', 20260708, -999, 'groceries', NULL, 1, NULL, 0, NULL);
                INSERT INTO transactions VALUES ('dead-parent', 'checking', 20260708, -777, NULL, NULL, 1, NULL, 1, NULL);
                INSERT INTO transactions VALUES ('dead-child', 'checking', 20260708, -777, 'groceries', NULL, 0, 'dead-parent', 0, NULL);
                INSERT INTO transactions VALUES ('deleted-account-row', 'deleted', 20260709, 99999, 'salary', NULL, 0, NULL, 0, NULL);
                INSERT INTO transactions VALUES ('future-row', 'checking', 20260720, 99999, 'salary', NULL, 0, NULL, 0, NULL);
                INSERT INTO transactions VALUES ('jul-late-expense', 'checking', 20260731, -4000, 'groceries', NULL, 0, NULL, 0, NULL);
                """)

            if extraTransactionCount > 0 {
                for index in 0..<extraTransactionCount {
                    let month = (index % 6) + 2
                    let day = (index % 28) + 1
                    let date = 20260000 + month * 100 + day
                    try db.execute(
                        sql: "INSERT INTO transactions VALUES (?, 'checking', ?, -100, 'groceries', NULL, 0, NULL, 0, NULL)",
                        arguments: ["bulk-\(index)", date]
                    )
                }
            }
            if !extraSQL.isEmpty {
                try db.execute(sql: extraSQL)
            }
        }
        return url
    }

    private func makeSnapshot(netWorth: Int, hasData: Bool = true) -> ReportsDashboardSnapshot {
        let point1 = ReportValuePoint(dayID: "2026-07-01", value: netWorth - 10_000)
        let point2 = ReportValuePoint(dayID: "2026-07-16", value: netWorth)
        let comparisonPoints = [
            DailyComparisonPoint(day: 1, current: 10_000, comparison: 8_000),
            DailyComparisonPoint(day: 2, current: 20_000, comparison: 15_000)
        ]
        let calendarDays = [
            TransactionCalendarDay(dayID: "2026-07-01", day: 1, income: 50_000, expenses: 10_000),
            TransactionCalendarDay(dayID: "2026-07-02", day: 2, income: 0, expenses: 0)
        ]
        return ReportsDashboardSnapshot(
            range: reportRange,
            hasData: hasData,
            netWorth: NetWorthReport(points: [point1, point2], balance: netWorth, change: 10_000),
            cashFlow: CashFlowSummary(month: "2026-07", income: 50_000, expenses: 10_000, net: 40_000, uncategorized: 0),
            monthComparison: MonthComparisonReport(
                currentMonth: "2026-07",
                comparisonMonth: "2026-06",
                points: comparisonPoints,
                variance: 5_000
            ),
            budgetOverview: BudgetOverviewReport(
                month: "2026-07",
                actualPoints: [ReportValuePoint(dayID: "2026-07-16", value: 20_000)],
                budgetPoints: [ReportValuePoint(dayID: "2026-07-31", value: 30_000)],
                actualExpenses: 20_000,
                budgetedExpenses: 30_000,
                variance: -10_000
            ),
            threeMonthAverage: ThreeMonthAverageReport(
                month: "2026-07",
                points: comparisonPoints,
                currentExpenses: 20_000,
                averageExpenses: 15_000,
                variance: 5_000
            ),
            transactionCalendar: [
                TransactionCalendarMonth(
                    month: "2026-07",
                    leadingBlankCount: 3,
                    days: calendarDays,
                    income: 50_000,
                    expenses: 10_000
                )
            ]
        )
    }
}

private enum ReportsTestError: Error {
    case failed
}

@MainActor
private final class FakeReportsRepository: ReportsRepositoryProtocol {
    let cached: ReportsDashboardSnapshot?
    var refreshed: [ReportsDashboardSnapshot]
    let error: Error?
    var refreshCount = 0

    init(
        cached: ReportsDashboardSnapshot?,
        refreshed: [ReportsDashboardSnapshot] = [],
        error: Error? = nil
    ) {
        self.cached = cached
        self.refreshed = refreshed
        self.error = error
    }

    func cachedReportsDashboard(
        budgetID: String,
        range: ReportDateRange,
        rememberedFilters: [ReportCardKind: RememberedReportFilters]
    ) -> ReportsDashboardSnapshot? {
        cached
    }

    func refreshReportsDashboard(
        budgetID: String,
        range: ReportDateRange,
        rememberedFilters: [ReportCardKind: RememberedReportFilters]
    ) async throws -> ReportsDashboardSnapshot {
        refreshCount += 1
        if let error { throw error }
        guard !refreshed.isEmpty else { throw ReportsTestError.failed }
        return refreshed.removeFirst()
    }

    func reportExplorerSnapshot(
        budgetID: String,
        query: ReportExplorerQuery
    ) async throws -> ReportExplorerSnapshot {
        throw ReportsTestError.failed
    }
}
