import XCTest

@MainActor
final class TransactionSavedFiltersUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    func testSaveCurrentFilterApplyThenCancelManagementAndClear() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = [
            "-actualist-demo",
            "-actualist-replace-demo-for-ui-testing",
            "-actualist-screen", "spending",
        ]
        app.launch()
        XCTAssertTrue(app.navigationBars["Spending"].waitForExistence(timeout: 15))

        openSpendingFilterMenu(in: app)
        app.buttons["Uncleared"].tap()
        XCTAssertTrue(app.buttons["Clear Uncleared Filter"].waitForExistence(timeout: 5))
        app.buttons["Search Transactions"].tap()
        let search = app.textFields["Search Transactions"]
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.tap()
        search.typeText("market")

        openSpendingFilterMenu(in: app)
        let moreFilters = app.buttons["transaction-more-filters"]
        XCTAssertTrue(moreFilters.waitForExistence(timeout: 5))
        moreFilters.tap()
        XCTAssertTrue(app.staticTexts["More Filters"].waitForExistence(timeout: 5))
        selectFirstCategory(in: app)
        app.buttons["transaction-filter-apply"].tap()

        openSpendingFilterMenu(in: app)
        let savedFilters = app.buttons["transaction-saved-filters"]
        XCTAssertTrue(savedFilters.waitForExistence(timeout: 5))
        savedFilters.tap()
        XCTAssertTrue(app.staticTexts["Saved Filters"].waitForExistence(timeout: 5))

        let name = "Saved Category UI Test"
        let nameField = app.textFields["saved-transaction-filter-name"]
        XCTAssertTrue(nameField.waitForExistence(timeout: 5))
        nameField.tap()
        nameField.typeText(name)
        let save = app.buttons["saved-transaction-filter-save"]
        XCTAssertTrue(save.waitForExistence(timeout: 5))
        XCTAssertTrue(save.isHittable)
        save.tap()

        let savedName = app.staticTexts[name]
        XCTAssertTrue(savedName.waitForExistence(timeout: 10))
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
        // Saved as it is, so only the list and Done are left.
        XCTAssertTrue(nameField.waitForNonExistence(timeout: 5))
        XCTAssertFalse(save.exists)
        app.buttons["Done"].tap()
        XCTAssertTrue(app.staticTexts["Saved Filters"].waitForNonExistence(timeout: 5))

        let activeFilter = app.buttons["transaction-filter-clear-structured"]
        XCTAssertTrue(activeFilter.waitForExistence(timeout: 5))
        XCTAssertTrue(activeFilter.isHittable)
        activeFilter.tap()
        XCTAssertTrue(activeFilter.waitForNonExistence(timeout: 2))
        XCTAssertFalse(app.buttons["Clear Uncleared Filter"].exists)
        XCTAssertEqual(search.value as? String, "market")

        openSpendingFilterMenu(in: app)
        app.buttons["transaction-saved-filters"].tap()
        XCTAssertTrue(app.staticTexts["Saved Filters"].waitForExistence(timeout: 5))
        XCTAssertTrue(savedName.waitForExistence(timeout: 5))
        let notice = app.staticTexts["Existing filters will be cleared."]
        XCTAssertFalse(notice.exists, "A search alone is no filter")
        XCTAssertFalse(nameField.exists || save.exists, "There is nothing to save")
        savedName.tap()
        XCTAssertTrue(app.staticTexts["Saved Filters"].waitForNonExistence(timeout: 5))

        XCTAssertTrue(activeFilter.waitForExistence(timeout: 5))
        // Uncleared was saved as its two conditions beside the category.
        XCTAssertTrue(activeFilter.label.contains("3"), activeFilter.label)
        let savedChip = app.buttons["transaction-filter-edit-structured"]
        XCTAssertTrue(savedChip.label.contains(name))
        let status = app.buttons["transaction-filter-clear-status"]
        XCTAssertTrue(status.waitForNonExistence(timeout: 5))
        XCTAssertEqual(search.value as? String, "market")

        openSpendingFilterMenu(in: app)
        app.buttons["transaction-saved-filters"].tap()
        XCTAssertTrue(app.staticTexts["Saved Filters"].waitForExistence(timeout: 5))
        XCTAssertTrue(savedName.waitForExistence(timeout: 5))
        XCTAssertFalse(notice.exists || nameField.exists || save.exists, "The list's filter is saved as it is")
        app.buttons["Done"].tap()
        XCTAssertTrue(app.staticTexts["Saved Filters"].waitForNonExistence(timeout: 5))
        XCTAssertTrue(activeFilter.exists, "Dismissing filter management must not change the active query")
        XCTAssertFalse(status.exists)
        XCTAssertEqual(search.value as? String, "market")
        changeAndUpdateSavedFilter(named: name, in: app)

        openSpendingFilterMenu(in: app)
        app.buttons["Uncleared"].tap()
        XCTAssertTrue(status.waitForExistence(timeout: 5))
        XCTAssertTrue(savedChip.waitForNonExistence(timeout: 5), "A status takes the saved filter's place")
        XCTAssertEqual(search.value as? String, "market")
        status.tap()
        XCTAssertTrue(status.waitForNonExistence(timeout: 5))
        XCTAssertFalse(savedChip.exists)
        XCTAssertEqual(search.value as? String, "market")

        openSpendingFilterMenu(in: app)
        app.buttons["transaction-saved-filters"].tap()
        XCTAssertTrue(savedName.waitForExistence(timeout: 5))
        XCTAssertFalse(notice.exists)
        editRenameAndDeleteSavedFilter(named: name, in: app)
    }

    /// A changed saved filter offers both: the conditions over it, or as a new one.
    private func changeAndUpdateSavedFilter(named name: String, in app: XCUIApplication) {
        app.buttons["transaction-filter-edit-structured"].tap()
        let any = app.segmentedControls["transaction-filter-join"].buttons["Any (OR)"]
        XCTAssertTrue(any.waitForExistence(timeout: 5))
        any.tap()
        app.buttons["transaction-filter-apply"].tap()
        XCTAssertTrue(app.staticTexts["More Filters"].waitForNonExistence(timeout: 5))

        openSpendingFilterMenu(in: app)
        app.buttons["transaction-saved-filters"].tap()
        let update = app.buttons["saved-transaction-filter-update"]
        XCTAssertTrue(update.waitForExistence(timeout: 5))
        XCTAssertEqual(update.label, "Update \(name)")
        XCTAssertEqual(app.buttons["saved-transaction-filter-save"].label, "Save As New")
        attachAppScreenshot(named: "saved-filters-modified", app: app)
        update.tap()
        XCTAssertTrue(update.waitForNonExistence(timeout: 5))
        XCTAssertFalse(app.textFields["saved-transaction-filter-name"].exists)
        app.buttons["Done"].tap()
        XCTAssertTrue(app.staticTexts["Saved Filters"].waitForNonExistence(timeout: 5))
    }

    /// Through the dialogs: SwiftUI clears what a dialog presents before its button's task runs.
    private func editRenameAndDeleteSavedFilter(named name: String, in app: XCUIApplication) {
        let actions = app.buttons["Actions for \(name)"]
        XCTAssertTrue(actions.waitForExistence(timeout: 5))
        actions.tap()
        app.buttons["Edit"].tap()
        XCTAssertTrue(app.staticTexts["Edit Filter"].waitForExistence(timeout: 5))
        let amountSwitch = app.switches["transaction-filter-amount-enabled"].firstMatch
        XCTAssertTrue(amountSwitch.waitForExistence(timeout: 5))
        amountSwitch.switches.firstMatch.tap()
        app.buttons["Inflow"].tap()
        let amount = app.textFields["transaction-filter-amount-value"]
        XCTAssertTrue(amount.waitForExistence(timeout: 5))
        amount.tap()
        amount.typeText("1000")
        app.buttons["transaction-filter-apply"].tap()
        XCTAssertTrue(app.staticTexts["Edit Filter"].waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Amount (inflow) is 1,000.00"].waitForExistence(timeout: 5))

        actions.tap()
        app.buttons["Rename"].tap()
        let rename = app.alerts["Rename Saved Filter"]
        XCTAssertTrue(rename.waitForExistence(timeout: 5))
        rename.textFields.firstMatch.typeText(" 2")
        rename.buttons["Save"].tap()
        let renamed = app.buttons["Actions for \(name) 2"]
        XCTAssertTrue(renamed.waitForExistence(timeout: 5))

        renamed.tap()
        app.buttons["Delete"].tap()
        let confirm = app.buttons["Delete \(name) 2"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        confirm.tap()
        XCTAssertTrue(renamed.waitForNonExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["No Saved Filters"].exists)
        XCTAssertTrue(app.buttons["Actions for Food and Dining"].exists)
        XCTAssertTrue(app.buttons["Actions for Large Purchases"].exists)
    }

    private func selectFirstCategory(in app: XCUIApplication) {
        let selector = app.buttons["transaction-filter-select-category"]
        XCTAssertTrue(selector.waitForExistence(timeout: 5))
        selector.tap()
        XCTAssertTrue(app.navigationBars["Category"].waitForExistence(timeout: 5))
        let option = app.buttons.matching(
            NSPredicate(format: "identifier BEGINSWITH %@", "transaction-filter-option-category-")
        ).firstMatch
        XCTAssertTrue(option.waitForExistence(timeout: 10))
        option.tap()
        app.navigationBars["Category"].buttons.firstMatch.tap()
        XCTAssertTrue(app.staticTexts["More Filters"].waitForExistence(timeout: 5))
    }

    private func openSpendingFilterMenu(in app: XCUIApplication) {
        app.buttons["transaction-actions-menu"].tap()
        app.buttons["Filter Transactions"].tap()
    }
}
