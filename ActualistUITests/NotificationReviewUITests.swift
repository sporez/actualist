import XCTest

@MainActor
final class NotificationReviewUITests: XCTestCase {
    private func launchReview(seconds: Int? = nil) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = [
            "-actualist-demo", "-actualist-replace-demo-for-ui-testing",
            "-actualist-screen", "spending/notification-review" + (seconds.map { "/\($0)" } ?? "")
        ]
        app.launch()
        let rows = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'transaction-row-'"))
        XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 20))
        return app
    }

    private func openAlert(_ app: XCUIApplication) -> XCUIElement {
        app.buttons["transaction-actions-menu"].tap()
        app.buttons["Open Demo Alert"].tap()
        let row = app.buttons["transaction-row-xfer-00158"]
        XCTAssertTrue(row.wait(for: \.isHittable, toEqual: true, timeout: 10))
        let one = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value == '1 pending'"), object: app.buttons["Search Transactions"]
        )
        wait(for: [one], timeout: 8)
        return row
    }

    func testSearchSurvivesLayoutChange() throws {
        let app = launchReview()
        let wide = app.collectionViews["Sidebar"].exists
        app.buttons["Search Transactions"].tap()
        let search = app.textFields["Search Transactions"]
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.tap()
        search.typeText("market")
        if wide {
            app.buttons["transaction-actions-menu"].tap()
            app.buttons["Fold Demo"].tap()
            XCTAssertTrue(app.collectionViews["Sidebar"].waitForNonExistence(timeout: 10))
        } else {
            XCUIDevice.shared.orientation = .landscapeLeft
        }
        defer { XCUIDevice.shared.orientation = .portrait }
        XCTAssertTrue(search.wait(for: \.isHittable, toEqual: true, timeout: 5))
        XCTAssertEqual(search.value as? String, "market")
    }

    func testFoldKeepsTheAlertRowAndHighlight() throws {
        let app = launchReview()
        guard app.collectionViews["Sidebar"].exists else { throw XCTSkip("Needs a wide window to fold") }
        let row = openAlert(app)
        for action in ["Fold Demo", "Unfold Demo"] {
            app.buttons["transaction-actions-menu"].tap()
            app.buttons[action].tap()
            let sidebar = app.collectionViews["Sidebar"]
            XCTAssertTrue(sidebar.wait(for: \.exists, toEqual: action == "Unfold Demo", timeout: 10))
            XCTAssertTrue(row.wait(for: \.isHittable, toEqual: true, timeout: 8))
            XCTAssertEqual(row.value as? String, "New")
            XCTAssertEqual(app.buttons["Search Transactions"].value as? String, "1 pending")
            let shot = XCTAttachment(screenshot: app.screenshot())
            shot.lifetime = .keepAlways
            add(shot)
        }
    }

    func testBackgroundReturnEitherSideOfThirtySeconds() {
        for seconds in [29, 30] {
            let app = launchReview(seconds: seconds)
            let row = openAlert(app)
            let settings = XCUIApplication(bundleIdentifier: "com.apple.Preferences")
            settings.activate()
            XCTAssertTrue(settings.wait(for: .runningForeground, timeout: 5))
            XCTAssertTrue(app.wait(for: .runningBackground, timeout: 5) || app.state == .runningBackgroundSuspended)
            app.activate()
            XCTAssertTrue(row.wait(for: \.isHittable, toEqual: true, timeout: 8))
            let highlight = XCTNSPredicateExpectation(
                predicate: NSPredicate(format: seconds < 30 ? "value == 'New'" : "value != 'New'"), object: row
            )
            wait(for: [highlight], timeout: 5)
            XCTAssertEqual(app.buttons["Search Transactions"].value as? String, "1 pending")
            app.terminate()
        }
    }

    func testMountedSpendingReviewsOnlyVisibleRowsAndKeepsHighlight() throws {
        let app = launchReview()
        let rows = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'transaction-row-'"))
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
