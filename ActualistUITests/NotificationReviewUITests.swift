import XCTest

@MainActor
final class NotificationReviewUITests: XCTestCase {
    func testMountedSpendingReviewsOnlyVisibleRowsAndKeepsHighlight() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = [
            "-actualist-demo", "-actualist-replace-demo-for-ui-testing",
            "-actualist-screen", "spending/notification-review"
        ]
        app.launch()
        let rows = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'transaction-row-'"))
        XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 20))
        app.buttons["transaction-actions-menu"].tap()
        app.buttons["Filter Transactions"].tap()
        app.buttons["Cleared"].tap()
        let filter = app.buttons["Clear Cleared Filter"]
        XCTAssertTrue(filter.waitForExistence(timeout: 5))
        app.buttons["transaction-actions-menu"].tap()
        app.buttons["Open Demo Alert"].tap()
        XCTAssertTrue(filter.waitForNonExistence(timeout: 5))

        let search = app.buttons["Search Transactions"]
        let one = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == '1 pending'"), object: search)
        let result = XCTWaiter.wait(for: [one], timeout: 8)
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "notification-review"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        XCTAssertEqual(result, .completed)
        let highlighted = rows.matching(NSPredicate(format: "value == 'New'")).firstMatch
        XCTAssertTrue(highlighted.waitForExistence(timeout: 5))
        XCTAssertTrue(highlighted.isHittable)
        let second = rows.matching(NSPredicate(
            format: "value == 'New' AND identifier != %@", highlighted.identifier
        )).firstMatch
        XCTAssertTrue(second.scrollClearOfScreenEdges(in: app))
        let none = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == '0 pending'"), object: search)
        wait(for: [none], timeout: 5)
        XCTAssertTrue(second.isHittable)
    }
}
