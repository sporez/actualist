import XCTest

@MainActor
final class ReportExplorerUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    func testAdaptiveReportEntryFiltersResetAndContributorDrilldownInDarkTheme() throws {
        prepareDemo(theme: "Actual Purple (dark)", sampleValues: false)
        let app = launchDemo(screen: "budget")
        defer {
            app.terminate()
            restoreDefaults()
        }

        try openReportsFromNativeNavigation(in: app)
        try openReportCard(named: "This Month", in: app)
        XCTAssertTrue(app.navigationBars["This Month"].waitForExistence(timeout: 8))

        let rangeMenu = app.buttons["Report date range"]
        XCTAssertTrue(rangeMenu.waitForExistence(timeout: 5))
        rangeMenu.tap()
        for title in ["Month to Date", "Last 3 Months", "Last 6 Months", "Year to Date", "Custom Range…"] {
            XCTAssertTrue(app.buttons[title].waitForExistence(timeout: 3))
        }
        app.buttons["Last 3 Months"].tap()
        XCTAssertTrue(app.staticTexts["Last 3 Months"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["report-drilldown-button"].waitForExistence(timeout: 8))

        revealReportElement(
            app.descendants(matching: .any)["report-explorer-chart"].firstMatch,
            in: app, navigationTitle: "This Month"
        )
        attachAppScreenshot(named: "reports-chart-dark-\(layoutName(in: app))", app: app)
        openFilters(in: app)
        assertSwitch("report-filter-off-budget", equals: false, in: app)
        assertSwitch("report-filter-hidden-categories", equals: true, in: app)
        assertSwitch("report-filter-uncategorized", equals: true, in: app)

        let closedAccounts = app.buttons["Closed Accounts"]
        scrollUntilHittable(closedAccounts, in: filterScroller(in: app), direction: .down)
        closedAccounts.tap()
        let carLoan = assertSwitch("report-filter-account-carloan", equals: false, in: app)
        attachAppScreenshot(named: "reports-filter-closed-accounts-dark-\(layoutName(in: app))", app: app)
        carLoan.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        assertSwitch("report-filter-account-carloan", equals: true, in: app)
        assertSwitch("report-filter-off-budget", equals: true, fallbackDirection: .down, in: app)

        let noneButtons = try filterNoneButtons(in: app)
        scrollUntilHittable(noneButtons[0], in: filterScroller(in: app), direction: .down)
        noneButtons[0].tap()
        scrollUntilHittable(noneButtons[1], in: filterScroller(in: app), direction: .up)
        noneButtons[1].tap()

        let uncategorized = app.switches["report-filter-uncategorized"]
        scrollUntilHittable(uncategorized, in: filterScroller(in: app), direction: .up)
        assertSwitch("report-filter-uncategorized", equals: false, in: app)
        uncategorized.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        assertSwitch("report-filter-uncategorized", equals: true, in: app)
        app.buttons["report-filter-apply"].tap()

        XCTAssertTrue(app.staticTexts["Filter This Report"].waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["No Activity in This Range"].waitForExistence(timeout: 8))

        openFilters(in: app)
        assertSwitch("report-filter-account-checking", equals: false, in: app)
        assertSwitch("report-filter-account-savings", equals: false, in: app)
        assertSwitch("report-filter-account-credit", equals: false, in: app)
        assertSwitch("report-filter-uncategorized", equals: true, in: app)
        revealCategoryGroup("Essentials", in: app)
        assertSwitch("report-filter-category-rent", equals: false, in: app)
        attachAppScreenshot(named: "reports-filter-empty-dark-\(layoutName(in: app))", app: app)

        let reset = app.buttons["report-filter-reset"]
        scrollUntilHittable(reset, in: filterScroller(in: app), direction: .down)
        reset.tap()
        assertSwitch("report-filter-account-checking", equals: true, fallbackDirection: .down, in: app)
        app.buttons["report-filter-apply"].tap()

        XCTAssertTrue(app.staticTexts["Filter This Report"].waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.buttons["report-drilldown-button"].waitForExistence(timeout: 8))
        revealReportElement(
            app.buttons["report-drilldown-button"], in: app, navigationTitle: "This Month"
        )
        app.buttons["report-drilldown-button"].tap()

        XCTAssertTrue(app.navigationBars["This Month Transactions"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.descendants(matching: .any)["report-drilldown-view"].waitForExistence(timeout: 5))
        let count = app.staticTexts.matching(
            NSPredicate(format: "label MATCHES %@", "[1-9][0-9]* transactions? counted")
        ).firstMatch
        XCTAssertTrue(count.waitForExistence(timeout: 5))
        XCTAssertTrue(elements(in: app, identifierPrefix: "report-drilldown-row-").firstMatch.waitForExistence(timeout: 5))
        let countedRow = app.staticTexts.matching(NSPredicate(
            format: "identifier BEGINSWITH %@ AND label == %@",
            "report-drilldown-row-", "Counted"
        )).firstMatch
        XCTAssertTrue(countedRow.waitForExistence(timeout: 5))
        attachAppScreenshot(named: "reports-drilldown-dark-\(layoutName(in: app))", app: app)

        app.navigationBars["This Month Transactions"].buttons["This Month"].tap()
        XCTAssertTrue(app.navigationBars["This Month"].waitForExistence(timeout: 5))
        returnToReports(from: "This Month", in: app)
        try openReportCard(named: "Budget Overview", in: app)
        XCTAssertTrue(app.navigationBars["Budget Overview"].waitForExistence(timeout: 5))
        app.buttons["Report date range"].tap()
        app.buttons["Last 3 Months"].tap()
        XCTAssertTrue(app.staticTexts["Last 3 Months"].waitForExistence(timeout: 5))
        revealReportElement(
            app.descendants(matching: .any)["report-explorer-chart"].firstMatch,
            in: app, navigationTitle: "Budget Overview"
        )
        attachAppScreenshot(named: "reports-budget-chart-dark-\(layoutName(in: app))", app: app)
    }

    func testAdaptiveAverageAndNetWorthStayPrivateAtAccessibilitySizeInLightTheme() throws {
        prepareDemo(theme: "Actual Purple (light)", sampleValues: true)
        let app = launchDemo(
            screen: "budget",
            dynamicType: "UICTContentSizeCategoryAccessibilityXXXL"
        )
        defer {
            app.terminate()
            restoreDefaults()
        }
        try openReportsFromNativeNavigation(in: app)
        try openReportCard(named: "3-Month Average", in: app)
        XCTAssertTrue(app.navigationBars["3-Month Average"].waitForExistence(timeout: 8))

        XCTAssertFalse(app.buttons["Report date range"].exists)
        let comparisonMonth = app.buttons["Comparison month"]
        XCTAssertTrue(comparisonMonth.waitForExistence(timeout: 5))
        let initialMonth = comparisonMonthLabel(in: app)
        comparisonMonth.tap()
        XCTAssertTrue(app.buttons["Previous Month"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons["Next Month"].exists)
        app.buttons["Previous Month"].tap()
        let selectedMonth = waitForComparisonMonthChange(from: initialMonth, in: app)
        XCTAssertNotEqual(selectedMonth, initialMonth)
        let expectedRange = try XCTUnwrap(completedMonthRangeTitle(for: selectedMonth))
        XCTAssertTrue(app.staticTexts[expectedRange].waitForExistence(timeout: 8))
        stepBackToMonthWithContributors(from: selectedMonth, comparisonMonth: comparisonMonth, in: app)

        openFilters(in: app)
        let checking = assertSwitch("report-filter-account-checking", equals: true, in: app)
        XCTAssertFalse(checking.label.contains("Everyday Checking"))
        XCTAssertFalse(app.staticTexts["Everyday Checking"].exists)
        assertSwitch("report-filter-uncategorized", equals: true, in: app)
        app.buttons["report-filter-cancel"].tap()
        XCTAssertTrue(app.staticTexts["Filter This Report"].waitForNonExistence(timeout: 5))
        attachAppScreenshot(named: "reports-average-light-privacy-ax-\(layoutName(in: app))", app: app)

        let drilldown = app.buttons["report-drilldown-button"]
        revealReportElement(drilldown, in: app, navigationTitle: "3-Month Average")
        XCTAssertTrue(drilldown.isHittable)
        attachAppScreenshot(named: "reports-drilldown-button-light-privacy-ax-\(layoutName(in: app))", app: app)

        revealReportElement(
            app.descendants(matching: .any)["report-explorer-chart"].firstMatch,
            in: app, navigationTitle: "3-Month Average"
        )
        attachAppScreenshot(named: "reports-chart-light-privacy-ax-\(layoutName(in: app))", app: app)

        returnToReports(from: "3-Month Average", in: app)
        try openReportCard(named: "Net Worth", in: app)
        XCTAssertTrue(app.navigationBars["Net Worth"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["report-drilldown-button"].waitForExistence(timeout: 1))

        openFilters(in: app)
        assertSwitch("report-filter-account-checking", equals: true, in: app)
        assertSwitch(
            "report-filter-off-budget",
            equals: true,
            fallbackDirection: .down,
            in: app
        )
        XCTAssertFalse(app.switches["report-filter-uncategorized"].exists)
        XCTAssertEqual(elements(in: app, identifierPrefix: "report-filter-category-").count, 0)
        attachAppScreenshot(named: "reports-net-worth-filter-light-privacy-ax-\(layoutName(in: app))", app: app)
    }

    func testCalendarDetailStartsWithItsCardsAccountsAndTransfers() throws {
        prepareDemo(theme: "Actual Purple (dark)", sampleValues: false)
        let app = launchDemo(screen: "budget")
        defer {
            app.terminate()
            restoreDefaults()
        }

        try openReportsFromNativeNavigation(in: app)
        try openReportCard(named: "Transaction Calendar", in: app)
        XCTAssertTrue(app.navigationBars["Transaction Calendar"].waitForExistence(timeout: 8))

        openFilters(in: app)
        assertSwitch("report-filter-off-budget", equals: true, in: app)
        // The bundled calendar card excludes transfers across all accounts.
        assertSwitch("report-filter-transfers", equals: false, in: app)
        attachAppScreenshot(named: "reports-calendar-filter-dark-\(layoutName(in: app))", app: app)
        app.buttons["report-filter-cancel"].tap()
        XCTAssertTrue(app.staticTexts["Filter This Report"].waitForNonExistence(timeout: 5))
    }

    func testCustomRangeSheetCancelPreservesAndApplyKeepsSelectedDates() throws {
        prepareDemo(theme: "Actual Purple (dark)", sampleValues: false)
        let app = launchDemo(screen: "budget")
        defer {
            app.terminate()
            restoreDefaults()
        }

        try openReportsFromNativeNavigation(in: app)
        try openReportCard(named: "This Month", in: app)
        XCTAssertTrue(app.navigationBars["This Month"].waitForExistence(timeout: 8))

        app.buttons["Report date range"].tap()
        app.buttons["Last 3 Months"].tap()
        XCTAssertTrue(app.staticTexts["Last 3 Months"].waitForExistence(timeout: 8))

        openCustomRange(in: app)
        let startPicker = app.datePickers["report-custom-range-start"].buttons["Date Picker"]
        let endPicker = app.datePickers["report-custom-range-end"].buttons["Date Picker"]
        XCTAssertTrue(startPicker.waitForExistence(timeout: 5))
        XCTAssertTrue(endPicker.waitForExistence(timeout: 5))
        attachAppScreenshot(named: "reports-custom-range-dark-\(layoutName(in: app))", app: app)
        let hierarchy = XCTAttachment(string: app.debugDescription)
        hierarchy.name = "custom-range-native-date-controls"
        hierarchy.lifetime = .keepAlways
        add(hierarchy)
        let startDateValue = try XCTUnwrap(startPicker.value as? String)
        let endDateValue = try XCTUnwrap(endPicker.value as? String)
        XCTAssertFalse(startDateValue.isEmpty)
        XCTAssertFalse(endDateValue.isEmpty)
        app.buttons["report-custom-range-cancel"].tap()
        XCTAssertTrue(app.staticTexts["Choose the date range"].waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Last 3 Months"].waitForExistence(timeout: 5))

        openCustomRange(in: app)
        XCTAssertEqual(startPicker.value as? String, startDateValue)
        XCTAssertEqual(endPicker.value as? String, endDateValue)
        app.buttons["report-custom-range-apply"].tap()

        XCTAssertTrue(app.staticTexts["Choose the date range"].waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Custom Range"].waitForExistence(timeout: 8))
    }

    func testRememberedFiltersReopenOnlyTheirReportAcrossARelaunch() throws {
        var app = launchDemo(screen: "budget", replaceDemo: true)
        try openReportsFromNativeNavigation(in: app)
        let dashboard = reportCardLabel(named: "This Month", filtered: false, in: app)
        try openReportCard(named: "This Month", in: app)
        let unfiltered = primaryTotal(in: app)

        // Without the switch the filter lasts as long as the report is open.
        openFilters(in: app)
        assertSwitch("report-filter-remember", equals: false, in: app)
        setSwitch("report-filter-account-checking", to: false, in: app)
        applyFilters(in: app)
        let byHand = primaryTotal(in: app)
        XCTAssertNotEqual(byHand, unfiltered)
        XCTAssertEqual(activeFilters(in: app).label, "Report filtered, Filters")
        returnToReports(from: "This Month", in: app)
        XCTAssertEqual(reportCardLabel(named: "This Month", filtered: false, in: app), dashboard)
        try openReportCard(named: "This Month", in: app)
        XCTAssertEqual(primaryTotal(in: app), unfiltered)
        XCTAssertFalse(activeFilters(in: app).exists)

        // Cancel keeps neither the filter nor the switch.
        openFilters(in: app)
        setSwitch("report-filter-remember", to: true, in: app)
        setSwitch("report-filter-account-checking", to: false, in: app)
        app.buttons["report-filter-cancel"].tap()
        XCTAssertTrue(app.staticTexts["Filter This Report"].waitForNonExistence(timeout: 5))
        XCTAssertEqual(primaryTotal(in: app), unfiltered)

        openFilters(in: app)
        assertSwitch("report-filter-remember", equals: false, in: app)
        setSwitch("report-filter-remember", to: true, in: app)
        setSwitch("report-filter-account-checking", to: false, in: app)
        attachAppScreenshot(named: "reports-remember-filters-sheet-\(layoutName(in: app))", app: app)
        applyFilters(in: app)
        XCTAssertEqual(primaryTotal(in: app), byHand)
        XCTAssertEqual(activeFilters(in: app).label, "Report filtered, Remembered Filters")
        attachAppScreenshot(named: "reports-remembered-filters-\(layoutName(in: app))", app: app)
        returnToReports(from: "This Month", in: app)
        // The card's own numbers change, not only its marker.
        let filteredDashboard = reportCardLabel(named: "This Month", filtered: true, in: app)
        XCTAssertNotEqual(filteredDashboard.filter(\.isNumber), dashboard.filter(\.isNumber))
        XCTAssertFalse(reportCard(named: "3-Month Average", in: app).label.contains("Filtered"))
        attachAppScreenshot(named: "reports-overview-this-month-\(layoutName(in: app))", app: app)

        app.terminate()
        app = launchDemo(screen: "budget")
        try openReportsFromNativeNavigation(in: app)
        XCTAssertEqual(reportCardLabel(named: "This Month", filtered: true, in: app), filteredDashboard)
        try openReportCard(named: "Budget Overview", in: app)
        XCTAssertTrue(app.staticTexts["report-primary-total"].waitForExistence(timeout: 8))
        XCTAssertFalse(activeFilters(in: app).exists)
        returnToReports(from: "Budget Overview", in: app)
        try openReportCard(named: "This Month", in: app)
        XCTAssertTrue(activeFilters(in: app).waitForExistence(timeout: 8))
        XCTAssertEqual(primaryTotal(in: app), byHand)
        activeFilters(in: app).tap()
        XCTAssertTrue(app.staticTexts["Filter This Report"].waitForExistence(timeout: 5))
        assertSwitch("report-filter-remember", equals: true, in: app)
        assertSwitch("report-filter-account-checking", equals: false, in: app)
        app.buttons["report-filter-cancel"].tap()
    }

    func testAppliedResetAndSwitchingRememberOffBringBackTheReportsOwnFilters() throws {
        let app = launchDemo(screen: "budget", replaceDemo: true)
        try openReportsFromNativeNavigation(in: app)
        let dashboard = reportCardLabel(named: "Net Worth", filtered: false, in: app)
        attachAppScreenshot(named: "reports-overview-own-filters-\(layoutName(in: app))", app: app)
        try openReportCard(named: "Net Worth", in: app)
        let unfiltered = primaryTotal(in: app)
        openFilters(in: app)
        setSwitch("report-filter-remember", to: true, in: app)
        setSwitch("report-filter-account-checking", to: false, in: app)
        setSwitch("report-filter-account-savings", to: false, in: app)
        applyFilters(in: app)
        let filtered = primaryTotal(in: app)
        XCTAssertNotEqual(filtered, unfiltered)
        // Two accounts are left out, and the button names no number.
        XCTAssertEqual(activeFilters(in: app).label, "Report filtered, Remembered Filters")
        attachAppScreenshot(named: "reports-net-worth-remembered-\(layoutName(in: app))", app: app)
        returnToReports(from: "Net Worth", in: app)
        let filteredDashboard = reportCardLabel(named: "Net Worth", filtered: true, in: app)
        XCTAssertNotEqual(filteredDashboard.filter(\.isNumber), dashboard.filter(\.isNumber))
        attachAppScreenshot(named: "reports-overview-net-worth-\(layoutName(in: app))", app: app)
        try openReportCard(named: "Net Worth", in: app)
        XCTAssertEqual(primaryTotal(in: app), filtered)

        // An applied reset is what the report remembers from then on.
        openFilters(in: app)
        app.buttons["report-filter-reset"].tap()
        assertSwitch("report-filter-remember", equals: true, in: app)
        assertSwitch("report-filter-account-checking", equals: true, in: app)
        applyFilters(in: app)
        XCTAssertEqual(primaryTotal(in: app), unfiltered)
        XCTAssertFalse(activeFilters(in: app).exists)
        returnToReports(from: "Net Worth", in: app)
        XCTAssertEqual(reportCardLabel(named: "Net Worth", filtered: false, in: app), dashboard)
        try openReportCard(named: "Net Worth", in: app)
        XCTAssertEqual(primaryTotal(in: app), unfiltered)

        openFilters(in: app)
        assertSwitch("report-filter-remember", equals: true, in: app)
        setSwitch("report-filter-account-checking", to: false, in: app)
        applyFilters(in: app)
        XCTAssertEqual(activeFilters(in: app).label, "Report filtered, Remembered Filters")
        let withoutChecking = primaryTotal(in: app)
        XCTAssertNotEqual(withoutChecking, unfiltered)

        // Off forgets, and leaves the open report as it is.
        openFilters(in: app)
        setSwitch("report-filter-remember", to: false, in: app)
        applyFilters(in: app)
        XCTAssertEqual(primaryTotal(in: app), withoutChecking)
        XCTAssertEqual(activeFilters(in: app).label, "Report filtered, Filters")
        attachAppScreenshot(named: "reports-net-worth-temporary-\(layoutName(in: app))", app: app)
        returnToReports(from: "Net Worth", in: app)
        XCTAssertEqual(reportCardLabel(named: "Net Worth", filtered: false, in: app), dashboard)
        attachAppScreenshot(named: "reports-overview-forgotten-\(layoutName(in: app))", app: app)
        try openReportCard(named: "Net Worth", in: app)
        XCTAssertEqual(primaryTotal(in: app), unfiltered)
        XCTAssertFalse(activeFilters(in: app).exists)
    }

    private func primaryTotal(in app: XCUIApplication) -> String {
        let total = app.staticTexts["report-primary-total"]
        XCTAssertTrue(total.waitForExistence(timeout: 8))
        return total.label
    }

    private func activeFilters(in app: XCUIApplication) -> XCUIElement {
        app.buttons["report-filter-active"]
    }

    private func applyFilters(in app: XCUIApplication) {
        app.buttons["report-filter-apply"].tap()
        XCTAssertTrue(app.staticTexts["Filter This Report"].waitForNonExistence(timeout: 5))
    }

    private func setSwitch(_ identifier: String, to enabled: Bool, in app: XCUIApplication) {
        let toggle = assertSwitch(identifier, equals: !enabled, fallbackDirection: .down, in: app)
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        assertSwitch(identifier, equals: enabled, fallbackDirection: .down, in: app)
    }

    private enum ScrollDirection {
        case up
        case down
    }

    private func prepareDemo(theme: String, sampleValues: Bool) {
        let privacy = launchDemo(screen: "settings/privacy", replaceDemo: true)
        setSampleValues(sampleValues, in: privacy)
        privacy.terminate()

        let appearance = launchDemo(screen: "settings/appearance")
        setTheme(theme, in: appearance)
        appearance.terminate()
    }

    private func restoreDefaults() {
        let privacy = launchDemo(screen: "settings/privacy")
        setSampleValues(false, in: privacy)
        privacy.terminate()

        let appearance = launchDemo(screen: "settings/appearance")
        setTheme("Actual Purple (dark)", in: appearance)
        appearance.terminate()
    }

    private func openReportsFromNativeNavigation(in app: XCUIApplication) throws {
        let tabBar = app.tabBars.firstMatch
        let sidebar = app.collectionViews["Sidebar"]
        let shellReady = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in tabBar.exists || sidebar.exists },
            object: nil
        )
        XCTAssertEqual(XCTWaiter.wait(for: [shellReady], timeout: 15), .completed)

        if tabBar.exists {
            let reports = tabBar.buttons["Reports"]
            XCTAssertTrue(reports.waitForExistence(timeout: 5))
            reports.tap()
        } else {
            let reports = sidebar.cells.containing(.staticText, identifier: "Reports").firstMatch
            XCTAssertTrue(reports.waitForExistence(timeout: 5))
            reports.tap()
        }
        XCTAssertTrue(app.navigationBars["Reports"].waitForExistence(timeout: 10))
        XCTAssertTrue(reportCard(named: "Net Worth", in: app).waitForExistence(timeout: 8))
    }

    private func openReportCard(named title: String, in app: XCUIApplication) throws {
        let card = reportCard(named: title, in: app)
        let label = card.staticTexts[title].firstMatch
        let scroller = app.scrollViews.firstMatch
        let contentTop = app.navigationBars["Reports"].frame.maxY
        let contentBottom = app.tabBars.firstMatch.exists
            ? app.tabBars.firstMatch.frame.minY : app.frame.maxY
        for _ in 0..<10 {
            if label.exists, label.isHittable,
               label.frame.minY >= contentTop,
               label.frame.maxY <= contentBottom { break }
            dragTowardVisibleCenter(
                label, in: scroller,
                contentTop: contentTop, contentBottom: contentBottom
            )
        }
        XCTAssertTrue(label.waitForExistence(timeout: 5))
        XCTAssertTrue(label.isHittable)
        XCTAssertGreaterThanOrEqual(label.frame.minY, contentTop)
        XCTAssertLessThanOrEqual(label.frame.maxY, contentBottom)
        label.tap()
    }

    private func reportCard(named title: String, in app: XCUIApplication) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", title)).firstMatch
    }

    /// What the card reads once it shows, or no longer shows, that it is filtered.
    private func reportCardLabel(named title: String, filtered: Bool, in app: XCUIApplication) -> String {
        let card = reportCard(named: title, in: app)
        let shown = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: filtered ? "label CONTAINS 'Filtered'" : "NOT (label CONTAINS 'Filtered')"),
            object: card
        )
        XCTAssertEqual(XCTWaiter.wait(for: [shown], timeout: 8), .completed)
        return card.label
    }

    private func dragTowardVisibleCenter(
        _ element: XCUIElement,
        in scroller: XCUIElement,
        contentTop: CGFloat,
        contentBottom: CGFloat
    ) {
        let midpoint = (contentTop + contentBottom) / 2
        let maximumDrag = (contentBottom - contentTop) * 0.45
        let distance = element.exists
            ? max(-maximumDrag, min(maximumDrag, midpoint - element.frame.midY))
            : -maximumDrag
        let origin = scroller.coordinate(withNormalizedOffset: .zero)
        let start = origin.withOffset(CGVector(
            dx: scroller.frame.width * 0.5,
            dy: midpoint - scroller.frame.minY
        ))
        start.press(forDuration: 0.05, thenDragTo: start.withOffset(
            CGVector(dx: 0, dy: distance)
        ))
    }

    private func returnToReports(from title: String, in app: XCUIApplication) {
        let back = app.navigationBars[title].buttons["Reports"]
        XCTAssertTrue(back.waitForExistence(timeout: 5))
        back.tap()
        XCTAssertTrue(app.navigationBars["Reports"].waitForExistence(timeout: 8))
    }

    private func revealReportElement(
        _ element: XCUIElement, in app: XCUIApplication, navigationTitle: String
    ) {
        let contentTop = app.navigationBars[navigationTitle].frame.maxY
        let contentBottom = app.tabBars.firstMatch.exists
            ? app.tabBars.firstMatch.frame.minY : app.frame.maxY
        for _ in 0..<6 {
            if element.exists, element.frame.minY >= contentTop,
               element.frame.maxY <= contentBottom { break }
            dragTowardVisibleCenter(
                element, in: app.scrollViews.firstMatch,
                contentTop: contentTop, contentBottom: contentBottom
            )
        }
        XCTAssertTrue(element.exists)
        XCTAssertGreaterThanOrEqual(element.frame.minY, contentTop)
        XCTAssertLessThanOrEqual(element.frame.maxY, contentBottom)
    }

    private func openFilters(in app: XCUIApplication) {
        let filters = app.buttons["report-filter-button"]
        XCTAssertTrue(filters.waitForExistence(timeout: 5))
        XCTAssertTrue(filters.isHittable)
        filters.tap()
        XCTAssertTrue(app.staticTexts["Filter This Report"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.descendants(matching: .any)["report-filter-sheet"].exists)
        XCTAssertTrue(app.buttons["report-filter-cancel"].waitForExistence(timeout: 5))
    }

    private func openCustomRange(in app: XCUIApplication) {
        app.buttons["Report date range"].tap()
        app.buttons["Custom Range…"].tap()
        XCTAssertTrue(app.staticTexts["Choose the date range"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.descendants(matching: .any)["report-custom-range-sheet"].exists)
        XCTAssertTrue(app.buttons["report-custom-range-cancel"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["report-custom-range-apply"].waitForExistence(timeout: 5))
    }

    private func filterNoneButtons(in app: XCUIApplication) throws -> [XCUIElement] {
        let buttons = app.buttons.matching(NSPredicate(format: "label == 'None'"))
        let bothLoaded = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in buttons.count == 2 },
            object: nil
        )
        if XCTWaiter.wait(for: [bothLoaded], timeout: 3) != .completed {
            let scroller = filterScroller(in: app)
            for _ in 0..<5 where buttons.count < 2 { scroller.swipeUp() }
        }
        XCTAssertEqual(buttons.count, 2)
        return buttons.allElementsBoundByIndex
    }

    private func revealCategoryGroup(_ title: String, in app: XCUIApplication) {
        let category = app.switches["report-filter-category-rent"]
        guard !category.exists else { return }
        let group = app.buttons[title]
        scrollUntilHittable(group, in: filterScroller(in: app), direction: .up)
        XCTAssertTrue(group.isHittable)
        group.tap()
        XCTAssertTrue(category.waitForExistence(timeout: 5))
    }

    private func comparisonMonthLabel(in app: XCUIApplication) -> String {
        let monthPattern = NSPredicate(format: "label MATCHES %@", "[A-Za-z]+ [0-9]{4}")
        let month = app.staticTexts.matching(monthPattern).firstMatch
        XCTAssertTrue(month.waitForExistence(timeout: 5))
        return month.label
    }

    private func completedMonthRangeTitle(for monthTitle: String) -> String? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .gmt

        let monthFormatter = DateFormatter()
        monthFormatter.calendar = calendar
        monthFormatter.timeZone = calendar.timeZone
        monthFormatter.locale = .current
        monthFormatter.dateFormat = "MMMM yyyy"
        guard let start = monthFormatter.date(from: monthTitle),
              let nextMonth = calendar.date(byAdding: .month, value: 1, to: start),
              let end = calendar.date(byAdding: .day, value: -1, to: nextMonth) else {
            return nil
        }

        let dayFormatter = DateFormatter()
        dayFormatter.calendar = calendar
        dayFormatter.timeZone = calendar.timeZone
        dayFormatter.locale = .current
        dayFormatter.dateFormat = "MMM d, yyyy"
        return "\(dayFormatter.string(from: start)) – \(dayFormatter.string(from: end))"
    }

    private func waitForComparisonMonthChange(
        from initialMonth: String,
        in app: XCUIApplication
    ) -> String {
        let monthPattern = NSPredicate(format: "label MATCHES %@", "[A-Za-z]+ [0-9]{4}")
        let month = app.staticTexts.matching(monthPattern).firstMatch
        let changed = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label != %@", initialMonth),
            object: month
        )
        XCTAssertEqual(XCTWaiter.wait(for: [changed], timeout: 8), .completed)
        return month.label
    }

    /// The bundled demo budget's data ends on a fixed date while the
    /// comparison month starts from today, so a recent month can be empty and
    /// hide the drilldown. Step back until a month has contributing
    /// transactions; the cap bounds the walk if the demo data ages out.
    private func stepBackToMonthWithContributors(
        from month: String,
        comparisonMonth: XCUIElement,
        in app: XCUIApplication
    ) {
        var month = month
        var steps = 0
        while !app.buttons["report-drilldown-button"].waitForExistence(timeout: 2), steps < 12 {
            comparisonMonth.tap()
            XCTAssertTrue(app.buttons["Previous Month"].waitForExistence(timeout: 3))
            app.buttons["Previous Month"].tap()
            month = waitForComparisonMonthChange(from: month, in: app)
            steps += 1
        }
        XCTAssertTrue(
            app.buttons["report-drilldown-button"].exists,
            "No demo month with contributing transactions within 12 months of \(month)"
        )
    }

    private func filterScroller(in app: XCUIApplication) -> XCUIElement {
        let sheet = app.descendants(matching: .any)["report-filter-sheet"]
        let scroller = sheet.descendants(matching: .scrollView).firstMatch
        XCTAssertTrue(scroller.isHittable)
        return scroller
    }

    private func scrollUntilHittable(
        _ element: XCUIElement,
        in scroller: XCUIElement,
        direction: ScrollDirection
    ) {
        for _ in 0..<8 where !element.isHittable {
            switch direction {
            case .up:
                scroller.swipeUp()
            case .down:
                scroller.swipeDown()
            }
        }
        XCTAssertTrue(element.waitForExistence(timeout: 3))
        XCTAssertTrue(element.isHittable)
    }

    @discardableResult
    private func assertSwitch(
        _ identifier: String,
        equals enabled: Bool,
        fallbackDirection: ScrollDirection = .up,
        in app: XCUIApplication
    ) -> XCUIElement {
        let toggle = app.switches[identifier]
        let scroller = filterScroller(in: app)
        for _ in 0..<8 where !toggle.isHittable {
            if toggle.exists {
                if toggle.frame.minY < scroller.frame.minY {
                    scroller.swipeDown()
                } else {
                    scroller.swipeUp()
                }
            } else {
                switch fallbackDirection {
                case .up:
                    scroller.swipeUp()
                case .down:
                    scroller.swipeDown()
                }
            }
        }
        XCTAssertTrue(toggle.waitForExistence(timeout: 3))
        XCTAssertTrue(toggle.isHittable)
        let expected = enabled ? "1" : "0"
        let value = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value == %@", expected),
            object: toggle
        )
        XCTAssertEqual(XCTWaiter.wait(for: [value], timeout: 5), .completed)
        return toggle
    }

    private func setSampleValues(_ enabled: Bool, in app: XCUIApplication) {
        let toggle = app.switches["Use Sample Values"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 10))
        let expected = enabled ? "1" : "0"
        if toggle.value as? String != expected {
            toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        }
        let changed = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value == %@", expected),
            object: toggle
        )
        XCTAssertEqual(XCTWaiter.wait(for: [changed], timeout: 5), .completed)
    }

    private func setTheme(_ themeName: String, in app: XCUIApplication) {
        let picker = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Theme'"))
            .firstMatch
        XCTAssertTrue(picker.waitForExistence(timeout: 10))
        if !picker.label.contains(themeName) {
            picker.tap()
            let theme = app.buttons[themeName]
            XCTAssertTrue(theme.waitForExistence(timeout: 5))
            theme.tap()
        }
        let selected = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label CONTAINS %@", themeName),
            object: picker
        )
        XCTAssertEqual(XCTWaiter.wait(for: [selected], timeout: 5), .completed)
    }

    private func launchDemo(
        screen: String,
        replaceDemo: Bool = false,
        dynamicType: String? = nil
    ) -> XCUIApplication {
        let app = XCUIApplication()
        // The demo's data ends 2026-08-31; pin Reports' "today" so the preset
        // ranges stay over that data after the run date moves on.
        app.launchArguments = ["-actualist-demo", "-actualist-screen", screen, "-actualist-report-today", "2026-08-31"]
        if replaceDemo {
            app.launchArguments.append("-actualist-replace-demo-for-ui-testing")
        }
        if let dynamicType {
            app.launchArguments += ["-UIPreferredContentSizeCategoryName", dynamicType]
        }
        app.launch()
        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 8))
        return app
    }

    private func elements(
        in app: XCUIApplication,
        identifierPrefix: String
    ) -> XCUIElementQuery {
        app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier BEGINSWITH %@", identifierPrefix)
        )
    }

    private func layoutName(in app: XCUIApplication) -> String {
        app.tabBars.firstMatch.exists ? "compact" : "wide"
    }
}
