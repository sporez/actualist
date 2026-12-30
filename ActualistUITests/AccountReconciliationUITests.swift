import XCTest

@MainActor
final class AccountReconciliationUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    func testAccountReconciliationOpensTargetSheetAndBalancedPanel() throws {
        let app = launchCheckingAccount()
        openReconciliationTarget(in: app)

        XCTAssertTrue(app.descendants(matching: .any)["reconciliation-target-field"].waitForExistence(timeout: 5))
        let targetField = app.descendants(matching: .any)["reconciliation-target-field"]
        XCTAssertTrue(targetField.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts[
            "Enter the balance your bank shows right now."
        ].exists)
        XCTAssertTrue(app.staticTexts["Cleared balance"].exists)
        XCTAssertTrue(app.staticTexts["Last reconciled"].exists)

        attachScreenScreenshot(named: "account-reconciliation-target-sheet")

        let start = app.buttons["reconciliation-start-button"]
        XCTAssertTrue(start.waitForExistence(timeout: 3))
        XCTAssertEqual(start.label, "Reconcile")
        XCTAssertTrue(start.isEnabled)
        start.tap()

        XCTAssertTrue(app.staticTexts["Reconciling"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Target"].exists)
        XCTAssertTrue(app.staticTexts["Cleared"].exists)
        XCTAssertTrue(app.staticTexts["Difference"].exists)
        XCTAssertTrue(app.buttons["reconciliation-lock-button"].waitForExistence(timeout: 3))

        attachScreenScreenshot(named: "account-reconciliation-balanced-panel")
    }

    @MainActor
    func testTargetAmountTypingReplacesExistingValueAndTappingEmptySpaceClearsKeyboard() throws {
        let app = launchCheckingAccount()
        openReconciliationTarget(in: app)

        let targetField = app.descendants(matching: .any)["reconciliation-target-field"]
        XCTAssertTrue(targetField.waitForExistence(timeout: 5))
        targetField.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))

        targetField.typeText("12.34")
        let value = targetField.value as? String ?? ""
        XCTAssertTrue(value.contains("12.34"), value)
        XCTAssertEqual(value.filter { $0 == "." }.count, 1, value)

        attachScreenScreenshot(named: "account-reconciliation-target-typing")

        // The sheet title is plain text above the keyboard; the Reconcile
        // button's label shares its text, so take the topmost match.
        let title = try XCTUnwrap(app.staticTexts.matching(identifier: "Reconcile").allElementsBoundByIndex
            .min { $0.frame.minY < $1.frame.minY })
        XCTAssertLessThan(title.frame.maxY, app.keyboards.firstMatch.frame.minY)
        title.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(app.waitUntilKeyboardDismissed())
    }

    @MainActor
    func testUnlockingReconciledTransactionRequiresConfirmationAndKeepsItCleared() throws {
        let app = launchCheckingAccount()
        openReconciliationTarget(in: app)

        let start = app.buttons["reconciliation-start-button"]
        XCTAssertTrue(start.waitForExistence(timeout: 5))
        XCTAssertTrue(start.isEnabled)
        start.tap()

        let lock = app.buttons["reconciliation-lock-button"]
        XCTAssertTrue(lock.waitForExistence(timeout: 5))
        XCTAssertTrue(lock.isEnabled)
        lock.tap()
        XCTAssertTrue(lock.waitForNonExistence(timeout: 5))

        let search = app.buttons["Search Transactions"]
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.tap()
        let searchField = app.textFields["Search Transactions"]
        XCTAssertTrue(searchField.waitForExistence(timeout: 5))
        searchField.tap()
        searchField.typeText("Payroll Inc")

        let paycheck = app.staticTexts["Payroll Inc"].firstMatch
        XCTAssertTrue(paycheck.waitForExistence(timeout: 5))
        paycheck.tap()
        XCTAssertTrue(app.navigationBars["Edit Transaction"].waitForExistence(timeout: 5))

        let cleared = app.switches["Cleared"]
        XCTAssertTrue(cleared.waitForExistence(timeout: 5))
        XCTAssertEqual(cleared.value as? String, "1")
        cleared.tap()

        let confirmation = app.staticTexts["Unlock Reconciled Transaction?"]
        XCTAssertTrue(confirmation.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Unlock Transaction"].exists)

        attachScreenScreenshot(named: "reconciled-transaction-unlock-confirmation")

        app.buttons["Unlock Transaction"].tap()
        XCTAssertTrue(confirmation.waitForNonExistence(timeout: 5))
        XCTAssertEqual(cleared.value as? String, "1")

        cleared.tap()
        let clearedPredicate = NSPredicate(format: "value == '0'")
        expectation(for: clearedPredicate, evaluatedWith: cleared)
        waitForExpectations(timeout: 5)
        XCTAssertFalse(confirmation.exists)
    }

    /// Each Undo takes back one step of a reconciliation, newest first: the date, the locks, then
    /// the adjustment.
    @MainActor
    func testHistoryUndoesAReconciliationOneStepAtATime() throws {
        let app = launchCheckingAccount()
        let balance = app.staticTexts["10,110.93"].firstMatch
        XCTAssertTrue(balance.waitForExistence(timeout: 5))
        openReconciliationTarget(in: app)
        XCTAssertTrue(app.staticTexts["Not yet reconciled"].exists)
        let targetField = app.descendants(matching: .any)["reconciliation-target-field"]
        targetField.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        targetField.typeText("10300")
        app.buttons["reconciliation-start-button"].tap()
        let adjust = app.buttons["reconciliation-adjustment-button"]
        XCTAssertTrue(adjust.waitForExistence(timeout: 5))
        adjust.tap()
        let lock = app.buttons["reconciliation-lock-button"]
        XCTAssertTrue(lock.waitForExistence(timeout: 5))
        lock.tap()
        XCTAssertTrue(lock.waitForNonExistence(timeout: 5))
        XCTAssertTrue(adjustmentRow("Reconciled", in: app).waitForExistence(timeout: 5))

        undoNewest("Updated reconciliation date", proposing: "Never", in: app)
        XCTAssertTrue(adjustmentRow("Reconciled", in: app).waitForExistence(timeout: 5))
        openReconciliationTarget(in: app)
        XCTAssertTrue(app.staticTexts["Not yet reconciled"].waitForExistence(timeout: 5))
        app.buttons["Close Reconciliation"].tap()
        XCTAssertTrue(targetField.waitForNonExistence(timeout: 5))

        undoNewest("Locked", proposing: "Unlocked", in: app)
        XCTAssertTrue(adjustmentRow("Cleared", in: app).waitForExistence(timeout: 5))
        XCTAssertFalse(balance.exists)

        undoNewest("Added", proposing: "Deleted", in: app)
        XCTAssertTrue(balance.waitForExistence(timeout: 5))
        XCTAssertFalse(adjustmentRow("Cleared", in: app).exists)
        attachScreenScreenshot(named: "reconciliation-undone")
    }

    /// Undoes from the History sheet and comes back to the account.
    @MainActor
    private func undoNewest(_ title: String, proposing proposed: String, in app: XCUIApplication) {
        let compact = app.usesCompactLayout
        let sidebar = app.collectionViews["Sidebar"]
        let budget = compact
            ? app.tabBars.buttons["Budget"]
            : sidebar.cells.containing(.staticText, identifier: "Budget").firstMatch
        XCTAssertTrue(budget.waitForExistence(timeout: 5))
        budget.tap()
        let actions = app.buttons["Budget Actions"]
        XCTAssertTrue(actions.waitForExistence(timeout: 5))
        actions.tap()
        app.buttons["History"].tap()
        let undo = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Undo \(title)"))
        XCTAssertTrue(undo.firstMatch.waitForExistence(timeout: 10))
        XCTAssertEqual(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Undo '")).count, 1)
        attachScreenScreenshot(named: "reconciliation-history-\(title)")
        undo.firstMatch.tap()
        let confirm = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Confirm undo of'")).firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts[proposed].exists)
        attachScreenScreenshot(named: "reconciliation-undo-review-\(title)")
        confirm.tap()
        XCTAssertTrue(app.staticTexts["Undo Action"].waitForNonExistence(timeout: 10))
        app.buttons["history-close"].tap()
        XCTAssertTrue(app.buttons["history-close"].waitForNonExistence(timeout: 5))
        let account = compact ? app.tabBars.buttons["Accounts"] : sidebar.staticTexts["Everyday Checking"]
        XCTAssertTrue(account.waitForExistence(timeout: 5))
        account.tap()
        XCTAssertTrue(app.navigationBars["Everyday Checking"].waitForExistence(timeout: 5))
    }

    @MainActor
    private func adjustmentRow(_ status: String, in app: XCUIApplication) -> XCUIElement {
        app.buttons.matching(NSPredicate(
            format: "label CONTAINS 'Reconciliation balance adjustment' AND label ENDSWITH %@", status
        )).firstMatch
    }

    @MainActor
    private func launchCheckingAccount() -> XCUIApplication {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = [
            "-actualist-demo",
            "-actualist-replace-demo-for-ui-testing",
            "-actualist-screen", "accounts",
        ]
        app.launch()
        XCTAssertTrue(app.navigationBars["Accounts"].waitForExistence(timeout: 15))

        let checking = app.staticTexts["Everyday Checking"].firstMatch
        XCTAssertTrue(checking.waitForExistence(timeout: 5))
        checking.tap()
        XCTAssertTrue(app.navigationBars["Everyday Checking"].waitForExistence(timeout: 5))
        return app
    }

    @MainActor
    private func openReconciliationTarget(in app: XCUIApplication) {
        let accountActions = app.buttons["Account Actions"]
        XCTAssertTrue(accountActions.waitForExistence(timeout: 5))
        accountActions.tap()
        let reconcile = app.buttons["Reconcile"]
        XCTAssertTrue(reconcile.waitForExistence(timeout: 3))
        reconcile.tap()
        XCTAssertTrue(app.descendants(matching: .any)["reconciliation-target-field"].waitForExistence(timeout: 5))
    }
}
