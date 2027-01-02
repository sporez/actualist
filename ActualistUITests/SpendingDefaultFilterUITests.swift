import XCTest

/// Spending's default saved filter, on the demo's rows: Index Fund is off budget, the others are on budget.
@MainActor
final class SpendingDefaultFilterUITests: XCTestCase {
    private static let onBudgetRow = "transaction-row-int-00157"
    private static let offBudgetRow = "transaction-row-market-change-11"
    private static let utilitiesRow = "transaction-row-util-00145"
    private static let diningRow = "transaction-row-din-00151"
    private static let clearedDiningRow = "transaction-row-snacks"

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    func testFilterSavedAsDefaultOpensSpendingFilteredUntilRemoved() throws {
        var app = launchSpending(replaceDemo: true)
        assertRows([Self.onBudgetRow, Self.offBudgetRow], missing: [], in: app)
        filterMenu("transaction-more-filters", in: app)
        let operation = app.buttons["transaction-filter-operation-account"]
        XCTAssertTrue(operation.waitForExistence(timeout: 5))
        operation.tap()
        app.buttons["Is on budget"].tap()
        app.buttons["transaction-filter-apply"].tap()
        assertRows([Self.onBudgetRow, Self.diningRow], missing: [Self.offBudgetRow], in: app)
        XCTAssertEqual(activeFilter(in: app).label, "More Filters, 1 condition")

        openSavedFilters(in: app)
        let toggle = app.switches["saved-transaction-filter-create-default"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        XCTAssertEqual(toggle.value as? String, "0")
        let name = app.textFields["saved-transaction-filter-name"]
        name.tap()
        name.typeText("On Budget")
        toggle.switches.firstMatch.tap()
        XCTAssertEqual(toggle.value as? String, "1")
        attachAppScreenshot(named: "spending-default-create-\(layoutName(in: app))", app: app)
        app.buttons["saved-transaction-filter-save"].tap()
        let saved = savedFilter("On Budget", in: app)
        XCTAssertTrue(saved.waitForExistence(timeout: 10))
        XCTAssertTrue(saved.label.contains("Default filter"), saved.label)
        XCTAssertTrue(saved.label.contains("Filtering now"), saved.label)
        XCTAssertTrue(saved.isSelected)
        attachAppScreenshot(named: "spending-default-saved-\(layoutName(in: app))", app: app)
        XCTAssertFalse(saved.label.contains("modified"), saved.label)
        closeSavedFilters(in: app)
        assertRows([Self.onBudgetRow, Self.diningRow], missing: [Self.offBudgetRow], in: app)
        XCTAssertEqual(activeFilter(in: app).label, "On Budget, default filter, 1 condition")
        XCTAssertFalse(statusFilter(in: app).exists)
        attachAppScreenshot(named: "spending-default-saved-list-\(layoutName(in: app))", app: app)

        app = relaunchSpending(app)
        XCTAssertTrue(activeFilter(in: app).waitForExistence(timeout: 10))
        XCTAssertEqual(activeFilter(in: app).label, "On Budget, default filter, 1 condition")
        assertRows([Self.onBudgetRow], missing: [Self.offBudgetRow], in: app)
        attachAppScreenshot(named: "spending-default-relaunched-\(layoutName(in: app))", app: app)

        // Clearing lasts through a tab change, and an account's register never takes the default.
        app.buttons["transaction-filter-clear-structured"].tap()
        assertRows([Self.onBudgetRow, Self.offBudgetRow], missing: [], in: app)
        openAccount("Index Fund", rowID: "invest", in: app)
        assertRows([Self.offBudgetRow], missing: [], in: app)
        XCTAssertFalse(activeFilter(in: app).exists)
        app.buttons["Account Actions"].tap()
        app.buttons["Filter Transactions"].tap()
        app.buttons["transaction-saved-filters"].tap()
        XCTAssertTrue(savedFilter("On Budget", in: app).waitForExistence(timeout: 10))
        XCTAssertFalse(savedFilter("On Budget", in: app).label.contains("Default filter"))
        app.buttons["Actions for On Budget"].tap()
        XCTAssertTrue(app.buttons["Edit"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Remove as Default"].exists || app.buttons["Set as Default"].exists)
        app.buttons["Edit"].tap()
        app.buttons["transaction-filter-cancel"].tap()
        closeSavedFilters(in: app)
        select("Spending", in: app)
        assertRows([Self.onBudgetRow, Self.offBudgetRow], missing: [], in: app)
        XCTAssertFalse(activeFilter(in: app).exists)

        app = relaunchSpending(app)
        XCTAssertTrue(activeFilter(in: app).waitForExistence(timeout: 10))
        openSavedFilters(in: app)
        savedFilterAction("Remove as Default", of: "On Budget", in: app)
        XCTAssertFalse(savedFilter("On Budget", in: app).label.contains("Default filter"))
        closeSavedFilters(in: app)
        XCTAssertEqual(activeFilter(in: app).label, "On Budget, 1 condition")

        app = relaunchSpending(app)
        assertRows([Self.onBudgetRow, Self.offBudgetRow], missing: [], in: app)
        XCTAssertFalse(activeFilter(in: app).exists)
    }

    func testDefaultChosenFromTheMenuAppliesAtOnceAndGoesWithItsFilter() throws {
        var app = launchSpending(replaceDemo: true)
        openFilterMenu(in: app)
        app.buttons["Uncategorized"].tap()
        openSavedFilters(in: app)
        XCTAssertTrue(app.staticTexts["Uncategorized can't be saved in a filter. Remove it in More Filters first."].exists)
        assertNothingToSave(in: app)
        attachAppScreenshot(named: "saved-filters-uncategorized-\(layoutName(in: app))", app: app)
        closeSavedFilters(in: app)
        openFilterMenu(in: app)
        app.buttons["Cleared"].tap()
        assertRows([Self.utilitiesRow], missing: [Self.diningRow], in: app)
        // A quick filter can be saved, and becomes the default only when asked.
        openSavedFilters(in: app)
        XCTAssertEqual(app.switches["saved-transaction-filter-create-default"].value as? String, "0")
        savedFilterAction("Set as Default", of: "Food and Dining", in: app, screenshot: "spending-default-menu")
        // One tap: the sheet closes and the list shows the default instead of the status.
        let closed = app.staticTexts["Saved Filters"].waitForNonExistence(timeout: 5)
        attachAppScreenshot(named: "spending-default-chosen-\(layoutName(in: app))", app: app)
        XCTAssertTrue(closed, "Set as Default left Saved Filters open")
        assertDefaultIsApplied(in: app)
        openSavedFilters(in: app)
        XCTAssertTrue(savedFilter("Food and Dining", in: app).label.contains("Default filter"))
        XCTAssertFalse(savedFilter("Large Purchases", in: app).label.contains("Default filter"))
        closeSavedFilters(in: app)

        app = relaunchSpending(app)
        assertDefaultIsApplied(in: app)

        // The list shows a filter as it is saved.
        openSavedFilters(in: app)
        assertNothingToSave(in: app)
        assertOriginalIsActiveDefault(in: app)
        attachAppScreenshot(named: "saved-filters-unchanged-default-\(layoutName(in: app))", app: app)
        duplicateFoodAndDining(in: app)
        closeSavedFilters(in: app)
        assertDefaultIsApplied(in: app)
        openSavedFilters(in: app)

        savedFilterAction("Delete", of: "Food and Dining", in: app)
        let confirm = app.buttons["Delete Food and Dining"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        confirm.tap()
        XCTAssertTrue(savedFilter("Food and Dining", in: app).waitForNonExistence(timeout: 5))
        closeSavedFilters(in: app)

        app = relaunchSpending(app)
        assertRows([Self.utilitiesRow, Self.diningRow], missing: [], in: app)
        XCTAssertFalse(activeFilter(in: app).exists)
    }

    /// The question comes up over the open sheet, which closes itself once the filter is replaced.
    func testSetAsDefaultAsksOverTheSheetBeforeUnsavedConditionsAreLost() throws {
        let app = launchSpending(replaceDemo: true)
        filterMenu("transaction-more-filters", in: app)
        let operation = app.buttons["transaction-filter-operation-account"]
        XCTAssertTrue(operation.waitForExistence(timeout: 5))
        operation.tap()
        app.buttons["Is on budget"].tap()
        app.buttons["transaction-filter-apply"].tap()
        assertRows([Self.onBudgetRow, Self.diningRow], missing: [Self.offBudgetRow], in: app)

        openSavedFilters(in: app)
        savedFilterAction("Set as Default", of: "Food and Dining", in: app)
        let question = app.alerts["Replace Current Filters?"]
        XCTAssertTrue(question.waitForExistence(timeout: 5))
        XCTAssertTrue(question.staticTexts[
            "Your unsaved filters will be lost. “Food and Dining” will also become the default."
        ].exists)
        question.buttons["Cancel"].tap()
        XCTAssertTrue(question.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Saved Filters"].exists)
        XCTAssertFalse(savedFilter("Food and Dining", in: app).label.contains("Default filter"))
        closeSavedFilters(in: app)
        XCTAssertEqual(activeFilter(in: app).label, "More Filters, 1 condition")
        assertRows([Self.onBudgetRow, Self.diningRow], missing: [Self.offBudgetRow], in: app)

        openSavedFilters(in: app)
        savedFilterAction("Set as Default", of: "Food and Dining", in: app)
        XCTAssertTrue(question.waitForExistence(timeout: 5))
        question.buttons["Replace"].tap()
        XCTAssertTrue(app.staticTexts["Saved Filters"].waitForNonExistence(timeout: 5))
        XCTAssertFalse(question.exists)
        assertDefaultIsApplied(in: app)
    }

    func testFiltersStayAcrossScreensAndRestoreDefaultBringsTheDefaultBack() throws {
        var app = launchSpending(replaceDemo: true)
        openFilterMenu(in: app)
        XCTAssertFalse(restoreDefault(in: app).exists)
        app.buttons["transaction-saved-filters"].tap()
        savedFilterAction("Set as Default", of: "Food and Dining", in: app)
        assertDefaultIsApplied(in: app)
        visitOtherScreens(in: app)
        assertDefaultIsApplied(in: app)

        // A status takes the default's place, over every account and category, until the default is restored.
        openFilterMenu(in: app)
        XCTAssertFalse(restoreDefault(in: app).exists)
        app.buttons["Cleared"].tap()
        XCTAssertTrue(app.buttons["Clear Cleared Filter"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons[Self.diningRow].waitForNonExistence(timeout: 5))
        attachAppScreenshot(named: "spending-status-over-default-\(layoutName(in: app))", app: app)
        assertClearedReplacedTheDefault(in: app)
        visitOtherScreens(in: app)
        assertClearedReplacedTheDefault(in: app)
        openFilterMenu(in: app)
        XCTAssertTrue(restoreDefault(in: app).waitForExistence(timeout: 5))
        attachAppScreenshot(named: "spending-restore-default-menu-\(layoutName(in: app))", app: app)
        restoreDefault(in: app).tap()
        assertDefaultIsApplied(in: app)
        attachAppScreenshot(named: "spending-default-restored-\(layoutName(in: app))", app: app)

        // The other way round, a saved filter takes the status's place.
        openFilterMenu(in: app)
        app.buttons["Cleared"].tap()
        assertClearedReplacedTheDefault(in: app)
        openSavedFilters(in: app)
        savedFilter("Food and Dining", in: app).tap()
        assertDefaultIsApplied(in: app)

        // Cleared stays cleared, with the default still on offer and used by the next launch.
        openFilterMenu(in: app)
        app.buttons["Cleared"].tap()
        app.buttons["Clear Cleared Filter"].tap()
        XCTAssertTrue(statusFilter(in: app).waitForNonExistence(timeout: 5))
        assertRows([Self.utilitiesRow, Self.diningRow], missing: [], in: app)
        visitOtherScreens(in: app)
        assertRows([Self.utilitiesRow, Self.diningRow], missing: [], in: app)
        XCTAssertFalse(activeFilter(in: app).exists)
        openFilterMenu(in: app)
        XCTAssertTrue(restoreDefault(in: app).waitForExistence(timeout: 5))
        app.buttons["transaction-saved-filters"].tap()
        XCTAssertTrue(savedFilter("Food and Dining", in: app).waitForExistence(timeout: 10))
        XCTAssertTrue(savedFilter("Food and Dining", in: app).label.contains("Default filter"))
        closeSavedFilters(in: app)
        app = relaunchSpending(app)
        assertDefaultIsApplied(in: app)

        // Forgetting the default keeps the saved filter and what the list shows.
        openSavedFilters(in: app)
        savedFilterAction("Remove as Default", of: "Food and Dining", in: app)
        XCTAssertTrue(savedFilter("Food and Dining", in: app).exists)
        closeSavedFilters(in: app)
        visitOtherScreens(in: app)
        assertRows([Self.diningRow], missing: [Self.utilitiesRow], in: app)
        app.buttons["transaction-filter-clear-structured"].tap()
        assertRows([Self.utilitiesRow, Self.diningRow], missing: [], in: app)
        openFilterMenu(in: app)
        XCTAssertFalse(restoreDefault(in: app).exists)
    }

    /// Cancelled, then refused while its conditions are the original's, then saved after a change.
    private func duplicateFoodAndDining(in app: XCUIApplication) {
        let rows = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'saved-transaction-filter-apply-'"))
        let save = app.buttons["transaction-filter-apply"]
        savedFilterAction("Duplicate", of: "Food and Dining", in: app, screenshot: "saved-filters-duplicate-menu")
        XCTAssertTrue(app.staticTexts["Duplicate Filter"].waitForExistence(timeout: 5))
        app.buttons["transaction-filter-cancel"].tap()
        XCTAssertTrue(save.waitForNonExistence(timeout: 5))
        XCTAssertEqual(rows.count, 2)

        savedFilterAction("Duplicate", of: "Food and Dining", in: app)
        let name = app.textFields["transaction-filter-new-name"]
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.tap()
        name.typeText("Dining Copy")
        attachAppScreenshot(named: "saved-filters-duplicate-editor-\(layoutName(in: app))", app: app)
        save.tap()
        let refusal = app.staticTexts[
            "These conditions are already saved as “Food and Dining”. Change a condition to save a new filter."
        ]
        let isVisible = XCTNSPredicateExpectation(predicate: NSPredicate(format: "hittable == true"), object: refusal)
        XCTAssertEqual(XCTWaiter.wait(for: [isVisible], timeout: 8), .completed, "The refusal is not in view")
        XCTAssertTrue(save.isEnabled)
        let transfer = app.segmentedControls["transaction-filter-flag-transfer"].buttons["No"]
        XCTAssertTrue(transfer.scrollClearOfScreenEdges(in: app))
        attachAppScreenshot(named: "saved-filters-duplicate-refused-\(layoutName(in: app))", app: app)
        transfer.tap()
        save.tap()
        XCTAssertTrue(save.waitForNonExistence(timeout: 5))

        let copy = savedFilter("Dining Copy", in: app)
        XCTAssertTrue(copy.waitForExistence(timeout: 5))
        XCTAssertEqual(rows.count, 3)
        XCTAssertFalse(copy.isSelected || copy.label.contains("Default filter"), copy.label)
        assertOriginalIsActiveDefault(in: app)
        attachAppScreenshot(named: "saved-filters-duplicate-saved-\(layoutName(in: app))", app: app)
    }

    private func assertNothingToSave(in app: XCUIApplication) {
        XCTAssertFalse(app.textFields["saved-transaction-filter-name"].exists)
        XCTAssertFalse(app.switches["saved-transaction-filter-create-default"].exists)
        XCTAssertFalse(app.buttons["saved-transaction-filter-save"].exists)
        XCTAssertFalse(app.buttons["saved-transaction-filter-update"].exists)
    }

    private func assertOriginalIsActiveDefault(in app: XCUIApplication) {
        let original = savedFilter("Food and Dining", in: app)
        XCTAssertTrue(original.isSelected)
        XCTAssertTrue(original.label.contains("Default filter") && original.label.contains("Filtering now"), original.label)
        XCTAssertFalse(original.label.contains("modified"), original.label)
    }

    // MARK: - Spending

    private func assertDefaultIsApplied(in app: XCUIApplication) {
        assertRows([Self.diningRow, Self.clearedDiningRow], missing: [Self.utilitiesRow], in: app)
        XCTAssertEqual(activeFilter(in: app).label, "Food and Dining, default filter, 1 condition")
        XCTAssertFalse(statusFilter(in: app).exists)
    }

    /// Cleared rows outside the default's categories, one of them in another account, under one pill.
    private func assertClearedReplacedTheDefault(in app: XCUIApplication) {
        assertRows([Self.utilitiesRow, Self.offBudgetRow], missing: [Self.diningRow], in: app)
        XCTAssertEqual(statusFilter(in: app).label, "Filtered: Cleared")
        XCTAssertFalse(activeFilter(in: app).exists)
    }

    private func restoreDefault(in app: XCUIApplication) -> XCUIElement {
        app.buttons["transaction-restore-default"]
    }

    private func openFilterMenu(in app: XCUIApplication) {
        app.buttons["transaction-actions-menu"].tap()
        app.buttons["Filter Transactions"].tap()
        XCTAssertTrue(app.buttons["transaction-saved-filters"].waitForExistence(timeout: 5))
    }

    private func launchSpending(replaceDemo: Bool) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-actualist-demo", "-actualist-screen", "spending"]
        if replaceDemo { app.launchArguments.append("-actualist-replace-demo-for-ui-testing") }
        app.launch()
        XCTAssertTrue(app.navigationBars["Spending"].waitForExistence(timeout: 15))
        return app
    }

    private func relaunchSpending(_ app: XCUIApplication) -> XCUIApplication {
        app.terminate()
        return launchSpending(replaceDemo: false)
    }

    private func assertRows(_ shown: [String], missing: [String], in app: XCUIApplication) {
        for row in shown { XCTAssertTrue(app.buttons[row].waitForExistence(timeout: 10), "\(row) is not listed") }
        for row in missing { XCTAssertTrue(app.buttons[row].waitForNonExistence(timeout: 5), "\(row) is listed") }
    }

    private func activeFilter(in app: XCUIApplication) -> XCUIElement {
        app.buttons["transaction-filter-edit-structured"]
    }

    private func statusFilter(in app: XCUIApplication) -> XCUIElement {
        app.buttons["transaction-filter-status"]
    }

    private func filterMenu(_ item: String, in app: XCUIApplication) {
        openFilterMenu(in: app)
        app.buttons[item].tap()
    }

    // MARK: - Saved Filters

    private func openSavedFilters(in app: XCUIApplication) {
        filterMenu("transaction-saved-filters", in: app)
        XCTAssertTrue(app.staticTexts["Saved Filters"].waitForExistence(timeout: 5))
        XCTAssertTrue(savedFilter("Large Purchases", in: app).waitForExistence(timeout: 10))
    }

    private func closeSavedFilters(in app: XCUIApplication) {
        app.buttons["Done"].tap()
        XCTAssertTrue(app.staticTexts["Saved Filters"].waitForNonExistence(timeout: 5))
    }

    private func savedFilter(_ name: String, in app: XCUIApplication) -> XCUIElement {
        app.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH 'saved-transaction-filter-apply-' AND label BEGINSWITH %@", name
        )).firstMatch
    }

    private func savedFilterAction(
        _ title: String, of name: String, in app: XCUIApplication, screenshot: String? = nil
    ) {
        app.buttons["Actions for \(name)"].tap()
        let action = app.buttons[title]
        XCTAssertTrue(action.waitForExistence(timeout: 5))
        if let screenshot { attachAppScreenshot(named: "\(screenshot)-\(layoutName(in: app))", app: app) }
        action.tap()
        XCTAssertTrue(action.waitForNonExistence(timeout: 5))
    }

    // MARK: - Navigation

    /// An account's register, then Reports, on iPad also Settings in the sidebar, then Spending again.
    private func visitOtherScreens(in app: XCUIApplication) {
        openAccount("Everyday Checking", rowID: "checking", in: app)
        XCTAssertFalse(activeFilter(in: app).exists)
        select("Reports", in: app)
        XCTAssertTrue(app.navigationBars["Reports"].waitForExistence(timeout: 8))
        if !app.usesCompactLayout {
            select("Settings", in: app)
            XCTAssertTrue(app.navigationBars["Reports"].waitForNonExistence(timeout: 8))
        }
        select("Spending", in: app)
        XCTAssertTrue(app.navigationBars["Spending"].waitForExistence(timeout: 8))
    }

    private func select(_ title: String, in app: XCUIApplication) {
        if app.tabBars.firstMatch.exists {
            app.tabBars.firstMatch.buttons[title].tap()
        } else {
            app.collectionViews["Sidebar"].staticTexts[title].tap()
        }
    }

    private func openAccount(_ name: String, rowID: String, in app: XCUIApplication) {
        if app.usesCompactLayout {
            select("Accounts", in: app)
            // The tab reopens on the register it last showed.
            if !app.navigationBars[name].waitForExistence(timeout: 2) {
                let row = app.buttons["account-row-\(rowID)"]
                XCTAssertTrue(row.waitForExistence(timeout: 8))
                row.tap()
            }
        } else {
            select(name, in: app)
        }
        XCTAssertTrue(app.navigationBars[name].waitForExistence(timeout: 8))
    }

    private func layoutName(in app: XCUIApplication) -> String {
        app.usesCompactLayout ? "compact" : "wide"
    }
}
