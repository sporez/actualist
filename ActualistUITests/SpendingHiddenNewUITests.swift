import XCTest

/// New transactions hidden by Spending's filters, marked through Settings → Developer → Mark Transactions
/// as New. Index Fund is off budget. The Search button's value is the demo's exact pending count.
@MainActor
final class SpendingHiddenNewUITests: XCTestCase {
    private static let onBudget = ["util-00145", "int-00157"]
    private static let offBudget = ["market-change-11", "invest-12-in"]

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    func testPickedTransactionsHiddenByTheDefaultWaitForOneTap() throws {
        var app = launch(replaceDemo: true)
        let hiddenRow = app.buttons["transaction-row-market-change-11"]
        XCTAssertTrue(hiddenRow.waitForExistence(timeout: 10))
        let hiddenRowBefore = hiddenRow.label
        saveOnBudgetDefault(in: app)
        XCTAssertFalse(indicator(in: app).exists)

        // Cancel marks nothing.
        openPicker(in: app)
        pick(["util-00145"], in: app)
        app.buttons["new-marker-cancel"].tap()
        XCTAssertTrue(app.buttons["new-marker-cancel"].waitForNonExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["developer-marked-new"].exists)

        app.buttons["developer-mark-new"].tap()
        pick(Self.onBudget + Self.offBudget, in: app)
        attachAppScreenshot(named: "new-marker-picker-\(layoutName(in: app))", app: app)
        XCTAssertEqual(app.buttons["new-marker-apply"].label, "Mark 4 as New")
        app.buttons["new-marker-apply"].tap()
        XCTAssertTrue(app.staticTexts["Marked 4 transactions as new."].waitForExistence(timeout: 8))
        attachAppScreenshot(named: "new-marker-developer-\(layoutName(in: app))", app: app)
        returnToSpending(in: app)

        assertIndicator("2 new transactions hidden by filters", in: app)
        assertPending(4, in: app)
        for id in Self.onBudget { XCTAssertEqual(app.buttons["transaction-row-\(id)"].value as? String, "New") }
        attachAppScreenshot(named: "hidden-new-indicator-\(layoutName(in: app))", app: app)

        // A status in the default's place hides others, and changing filters marks nothing.
        chooseFilter("Uncleared", in: app)
        assertIndicator("4 new transactions hidden by filters", below: app.buttons["transaction-filter-status"], in: app)
        XCTAssertFalse(activeFilter(in: app).exists)
        assertPending(4, in: app)
        attachAppScreenshot(named: "hidden-new-status-\(layoutName(in: app))", app: app)
        chooseFilter("transaction-restore-default", in: app)
        assertIndicator("2 new transactions hidden by filters", in: app)
        assertPending(4, in: app)

        // Leaving marks the two that were on screen, and never the hidden ones.
        select("Reports", in: app)
        XCTAssertTrue(app.navigationBars["Reports"].waitForExistence(timeout: 8))
        select("Spending", in: app)
        assertPending(2, in: app)
        assertIndicator("2 new transactions hidden by filters", in: app)

        indicator(in: app).tap()
        XCTAssertTrue(indicator(in: app).waitForNonExistence(timeout: 5))
        assertPending(0, in: app)
        XCTAssertEqual(activeFilter(in: app).label, "On Budget, default filter, 1 condition")
        for id in Self.onBudget { XCTAssertTrue(app.buttons["transaction-row-\(id)"].exists) }
        XCTAssertFalse(hiddenRow.exists)
        attachAppScreenshot(named: "hidden-new-marked-\(layoutName(in: app))", app: app)

        app.buttons["transaction-filter-clear-structured"].tap()
        XCTAssertTrue(hiddenRow.waitForExistence(timeout: 5))
        XCTAssertEqual(hiddenRow.label, hiddenRowBefore)
        XCTAssertNotEqual(hiddenRow.value as? String, "New")

        // Again, with one of them, through a relaunch.
        openPicker(in: app)
        pick(["market-change-11"], in: app)
        app.buttons["new-marker-apply"].tap()
        XCTAssertTrue(app.staticTexts["Marked 1 transaction as new."].waitForExistence(timeout: 8))
        app.terminate()
        app = launch(replaceDemo: false)
        assertIndicator("1 new transaction hidden by filters", in: app)
        assertPending(1, in: app)
        indicator(in: app).tap()
        XCTAssertTrue(indicator(in: app).waitForNonExistence(timeout: 5))
        assertPending(0, in: app)
    }

    // MARK: - Spending

    private func launch(replaceDemo: Bool) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-actualist-demo", "-actualist-screen", "spending/notification-review"]
        if replaceDemo { app.launchArguments.append("-actualist-replace-demo-for-ui-testing") }
        app.launch()
        XCTAssertTrue(app.navigationBars["Spending"].waitForExistence(timeout: 20))
        return app
    }

    private func indicator(in app: XCUIApplication) -> XCUIElement {
        app.buttons["spending-hidden-new"]
    }

    private func activeFilter(in app: XCUIApplication) -> XCUIElement {
        app.buttons["transaction-filter-edit-structured"]
    }

    private func chooseFilter(_ item: String, in app: XCUIApplication) {
        app.buttons["transaction-actions-menu"].tap()
        app.buttons["Filter Transactions"].tap()
        app.buttons[item].tap()
    }

    private func assertIndicator(_ label: String, below pill: XCUIElement? = nil, in app: XCUIApplication) {
        XCTAssertTrue(indicator(in: app).waitForExistence(timeout: 8))
        let counted = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label == %@", label), object: indicator(in: app)
        )
        XCTAssertEqual(XCTWaiter.wait(for: [counted], timeout: 8), .completed, indicator(in: app).label)
        XCTAssertTrue(indicator(in: app).isHittable)
        XCTAssertGreaterThanOrEqual(indicator(in: app).frame.height, 44)
        XCTAssertGreaterThanOrEqual(indicator(in: app).frame.minY, (pill ?? activeFilter(in: app)).frame.maxY)
    }

    private func assertPending(_ count: Int, in app: XCUIApplication) {
        let pending = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value == %@", "\(count) pending"), object: app.buttons["Search Transactions"]
        )
        XCTAssertEqual(XCTWaiter.wait(for: [pending], timeout: 8), .completed, "Not \(count) pending")
    }

    private func saveOnBudgetDefault(in app: XCUIApplication) {
        app.buttons["transaction-actions-menu"].tap()
        app.buttons["Filter Transactions"].tap()
        app.buttons["transaction-more-filters"].tap()
        let operation = app.buttons["transaction-filter-operation-account"]
        XCTAssertTrue(operation.waitForExistence(timeout: 5))
        operation.tap()
        app.buttons["Is on budget"].tap()
        app.buttons["transaction-filter-apply"].tap()
        XCTAssertTrue(activeFilter(in: app).waitForExistence(timeout: 5))
        app.buttons["transaction-actions-menu"].tap()
        app.buttons["Filter Transactions"].tap()
        app.buttons["transaction-saved-filters"].tap()
        let name = app.textFields["saved-transaction-filter-name"]
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.tap()
        name.typeText("On Budget")
        app.switches["saved-transaction-filter-create-default"].switches.firstMatch.tap()
        app.buttons["saved-transaction-filter-save"].tap()
        XCTAssertTrue(app.buttons["Actions for On Budget"].waitForExistence(timeout: 10))
        app.buttons["Done"].tap()
        XCTAssertTrue(app.staticTexts["Saved Filters"].waitForNonExistence(timeout: 5))
    }

    // MARK: - Settings

    private func openPicker(in app: XCUIApplication) {
        if app.usesCompactLayout {
            select("Budget", in: app)
            app.navigationBars.buttons["Settings"].tap()
        } else {
            select("Settings", in: app)
        }
        let developer = app.cells.containing(.staticText, identifier: "Developer").firstMatch
        if !app.navigationBars["Developer"].waitForExistence(timeout: 2) {
            XCTAssertTrue(developer.scrollClearOfScreenEdges(in: app))
            developer.tap()
        }
        let mark = app.buttons["developer-mark-new"]
        XCTAssertTrue(mark.scrollClearOfScreenEdges(in: app))
        mark.tap()
    }

    private func pick(_ ids: [String], in app: XCUIApplication) {
        XCTAssertTrue(app.buttons["new-marker-apply"].waitForExistence(timeout: 8))
        for id in ids {
            let row = app.buttons["new-marker-row-\(id)"]
            XCTAssertTrue(row.scrollClearOfScreenEdges(in: app), "\(id) is not on offer")
            row.tap()
            XCTAssertTrue(row.isSelected, "\(id) was not picked")
        }
    }

    private func returnToSpending(in app: XCUIApplication) {
        if app.usesCompactLayout {
            app.navigationBars["Developer"].buttons.firstMatch.tap()
            app.buttons["Close Settings"].tap()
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

    private func layoutName(in app: XCUIApplication) -> String {
        app.usesCompactLayout ? "compact" : "wide"
    }
}
