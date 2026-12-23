import XCTest

/// Opt-in live check against the disposable lab server. Skipped unless
/// `TEST_RUNNER_ACTUAL_LAB_URL` and `TEST_RUNNER_ACTUAL_LAB_PASSWORD` are set.
/// Needs a simulator with no signed-in session (uninstall the Dev app first);
/// it leaves the app signed in to the lab server.
@MainActor
final class LabBudgetSwitchUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
        let environment = ProcessInfo.processInfo.environment
        try XCTSkipIf(
            environment["ACTUAL_LAB_URL"] == nil || environment["ACTUAL_LAB_PASSWORD"] == nil,
            "Set TEST_RUNNER_ACTUAL_LAB_URL and TEST_RUNNER_ACTUAL_LAB_PASSWORD to run."
        )
    }

    func testDoubleTapOnPairBWhilePairAIsOpenEndsOnPairB() throws {
        signInAndOpen("Lab · Pair A").terminate()

        let app = XCUIApplication()
        app.launchArguments = ["-actualist-screen", "settings/budget-data"]
        app.launch()
        XCTAssertTrue(app.navigationBars["Budget & Data"].waitForExistence(timeout: 30))
        XCTAssertTrue(selected("Lab · Pair A", in: app).waitForExistence(timeout: 10))
        app.buttons["Change Budget"].tap()

        let anyLabBudget = app.buttons.containing(NSPredicate(format: "label CONTAINS %@", "Lab · ")).firstMatch
        XCTAssertTrue(anyLabBudget.waitForExistence(timeout: 30))
        // The picker lists every budget on the server and renders rows lazily,
        // so Pair B can sit below the fold until the list scrolls.
        let pairB = app.buttons.containing(NSPredicate(format: "label CONTAINS %@", "Lab · Pair B")).firstMatch
        XCTAssertTrue(pairB.scrollClearOfScreenEdges(in: app))
        pairB.doubleTap()

        XCTAssertTrue(selected("Lab · Pair B", in: app).waitForExistence(timeout: 120))
        XCTAssertFalse(app.buttons["Cancel"].waitForExistence(timeout: 3))
        XCTAssertFalse(selected("Lab · Pair A", in: app).exists)
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] %@", "error")).firstMatch.exists)
    }

    /// Budget Actions → Switch Budget, from Pair A to Pair B. Pair B may not
    /// be on the device yet, so it can download behind the cover first.
    func testSwitchBudgetMenuOpensPairB() throws {
        let app = signInAndOpen("Lab · Pair A")
        let actions = app.buttons["Budget Actions"]
        XCTAssertTrue(actions.waitForExistence(timeout: 30))
        actions.tap()
        let switchBudget = app.buttons["Switch Budget"]
        XCTAssertTrue(switchBudget.waitForExistence(timeout: 5))
        switchBudget.tap()
        let pairA = menuRow("Lab · Pair A", in: app)
        let pairB = menuRow("Lab · Pair B", in: app)
        XCTAssertTrue(pairB.waitForExistence(timeout: 5))
        XCTAssertTrue(isChecked(pairA))
        XCTAssertFalse(isChecked(pairB))
        pairB.tap()

        XCTAssertTrue(app.otherElements["budget-download-overlay"].waitForNonExistence(timeout: 120))
        XCTAssertFalse(app.alerts["Budget Not Opened"].exists)
        XCTAssertTrue(actions.waitForExistence(timeout: 30))
        actions.tap()
        XCTAssertTrue(switchBudget.waitForExistence(timeout: 5))
        switchBudget.tap()
        XCTAssertTrue(pairB.waitForExistence(timeout: 5))
        XCTAssertTrue(isChecked(pairB))
        XCTAssertFalse(isChecked(pairA))
    }

    /// Signs in to the lab server from a fresh install and opens `budget`.
    private func signInAndOpen(_ budget: String) -> XCUIApplication {
        let environment = ProcessInfo.processInfo.environment
        let onboarding = XCUIApplication()
        onboarding.launchArguments = ["-actualist-replace-demo-for-ui-testing"]
        onboarding.launch()
        let urlField = onboarding.textFields["Server URL"]
        XCTAssertTrue(urlField.waitForExistence(timeout: 20))
        urlField.tap()
        urlField.typeText(environment["ACTUAL_LAB_URL"] ?? "")
        onboarding.buttons["Continue"].tap()
        let passwordField = onboarding.secureTextFields["Server Password"]
        XCTAssertTrue(passwordField.waitForExistence(timeout: 30))
        passwordField.tap()
        passwordField.typeText(environment["ACTUAL_LAB_PASSWORD"] ?? "")
        onboarding.buttons["Connect with Password"].tap()

        let row = onboarding.buttons.containing(NSPredicate(format: "label CONTAINS %@", budget)).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 60))
        row.tap()
        XCTAssertTrue(onboarding.buttons["Budget Actions"].waitForExistence(timeout: 120))
        return onboarding
    }

    private func menuRow(_ name: String, in app: XCUIApplication) -> XCUIElement {
        app.buttons.containing(NSPredicate(format: "label CONTAINS %@", name)).firstMatch
    }

    private func isChecked(_ row: XCUIElement) -> Bool {
        row.value as? String == "1" || row.isSelected
    }

    private func selected(_ name: String, in app: XCUIApplication) -> XCUIElement {
        app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", name)).firstMatch
    }
}
