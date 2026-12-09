import XCTest

@MainActor
final class RulesUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    /// Actual's rule editor does not offer Transfer or Parent Transaction as
    /// conditions; rule runs never fill them, so they could never match.
    func testNewConditionFieldMenuOmitsTransferAndParent() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = [
            "-actualist-demo",
            "-actualist-replace-demo-for-ui-testing",
            "-actualist-screen", "rules",
        ]
        app.launch()

        let create = app.buttons["Create Rule"]
        XCTAssertTrue(create.waitForExistence(timeout: 15))
        create.tap()

        let addCondition = app.buttons["Add Condition"]
        XCTAssertTrue(addCondition.waitForExistence(timeout: 10))
        let fieldMenu = app.buttons["Field"].firstMatch
        if !fieldMenu.waitForExistence(timeout: 2) {
            addCondition.tap()
        }
        XCTAssertTrue(fieldMenu.waitForExistence(timeout: 5))
        let save = app.buttons["Save"]
        XCTAssertTrue(save.exists && save.isEnabled)
        fieldMenu.tap()

        XCTAssertTrue(app.buttons["Payee"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Account"].exists)
        XCTAssertTrue(app.buttons["Imported Payee"].exists)
        XCTAssertFalse(app.buttons["Transfer"].exists)
        XCTAssertFalse(app.buttons["Parent Transaction"].exists)
        XCTAssertFalse(app.buttons["Payee Name"].exists)
        XCTAssertFalse(app.buttons["Reconciled"].exists)

        // A newly chosen date is blank, and a blank date cannot be saved.
        app.buttons["Date"].firstMatch.tap()
        XCTAssertTrue(app.textFields["Year, month, or full date"].waitForExistence(timeout: 5))
        XCTAssertFalse(save.isEnabled)
    }
}
