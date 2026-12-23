import XCTest

@MainActor
final class TransactionCSVImportUITests: XCTestCase {
    override func setUpWithError() throws { continueAfterFailure = false }

    // Oracle gap: scroll a full review, change the selection and leave without saving.
    func testLargeImportKeepsChoicesWhileScrolling() {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        openImport(in: app, fixture: "large", resetDemo: true)
        let confirm = app.buttons["transaction-csv-import-confirm"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 20))
        XCTAssertTrue(confirm.label.contains("5000"), confirm.label)
        let row = app.buttons["transaction-csv-import-row-qif-row-1"].firstMatch
        tap(row)
        XCTAssertTrue(confirm.label.contains("4999"), confirm.label)
        let scroll = app.scrollViews.containing(.button, identifier: row.identifier).firstMatch
        scroll.swipeUp()
        app.swipeUp()
        XCTAssertFalse(row.exists && row.isHittable)
        capture("large-scrolled", in: app)
        for _ in 0..<5 where !row.exists || !row.isHittable { app.swipeDown() }
        XCTAssertTrue(row.isHittable)
        XCTAssertTrue(row.label.contains("Skipped"), row.label)
        tap(app.buttons["transaction-csv-import-cancel"])
        XCTAssertTrue(confirm.waitForNonExistence(timeout: 5))
    }

    // Oracle gap: conditional settings controls, the displayed sign and returning to the last good review.
    func testImportSettingsRebuildReviewAndRecoverUnreadableDate() {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        openImport(in: app, fixture: "clean", resetDemo: true)
        assertPreview(in: app, negative: false, capture: "clean")
        tap(app.buttons["transaction-csv-import-settings"])
        let review = app.buttons["csv-settings-review"]
        XCTAssertTrue(review.waitForExistence(timeout: 5))
        capture("settings", in: app)
        let reimport = app.switches["csv-settings-reimport"].firstMatch
        XCTAssertTrue(reimport.scrollClearOfScreenEdges(in: app))
        XCTAssertEqual(reimport.value as? String, "1")
        toggle("csv-settings-merge", on: false, in: app)
        XCTAssertTrue(reimport.waitForNonExistence(timeout: 5))
        toggle("csv-settings-merge", on: true, in: app)
        XCTAssertTrue(reimport.waitForExistence(timeout: 5))
        XCTAssertEqual(reimport.value as? String, "1")
        let start = app.datePickers["csv-settings-start-date"].firstMatch
        toggle("csv-settings-since", on: true, in: app)
        XCTAssertTrue(start.scrollClearOfScreenEdges(in: app))
        capture("import-options", in: app)
        toggle("csv-settings-since", on: false, in: app)
        XCTAssertTrue(start.waitForNonExistence(timeout: 5))

        // Reopen at the top instead of scrolling back through a lazy Form.
        tap(app.buttons["csv-settings-cancel"])
        tap(app.buttons["transaction-csv-import-settings"])
        XCTAssertTrue(review.waitForExistence(timeout: 5))
        toggle("csv-settings-flip", on: true, in: app)
        capture("flipped", in: app)
        reviewThenCancel(in: app, negative: true, capture: "flipped-review")
        app.terminate()

        app.launchArguments = ["-actualist-demo", "-actualist-screen", "settings/appearance"]
        app.launch()
        XCTAssertTrue(app.navigationBars["Appearance"].waitForExistence(timeout: 15))
        tap(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Theme'")).firstMatch)
        tap(app.buttons["Actual Purple (light)"])
        app.terminate()

        openImport(in: app, fixture: "invalid-date", accessibility: true)
        XCTAssertTrue(review.waitForExistence(timeout: 10))
        XCTAssertFalse(review.isEnabled)
        let problem = app.descendants(matching: .any)["csv-settings-problem"].firstMatch
        XCTAssertTrue(problem.waitForExistence(timeout: 5))
        capture("invalid-date-light-accessibility", in: app)
        let date = app.buttons["csv-settings-field-date"].firstMatch
        if !date.isHittable { XCTAssertTrue(date.scrollClearOfScreenEdges(in: app)) }
        date.tap()
        tap(app.buttons["Posted"])
        XCTAssertTrue(problem.waitForNonExistence(timeout: 5))
        XCTAssertTrue(review.wait(for: \.isEnabled, toEqual: true, timeout: 5))
        capture("corrected-settings-light-accessibility", in: app)
        reviewThenCancel(in: app, negative: false, capture: "corrected-review-light-accessibility")
        app.terminate()

        // Import once into the disposable demo and offer the same file again.
        openImport(in: app, fixture: "clean", resetDemo: true)
        let confirm = app.buttons["transaction-csv-import-confirm"]
        tap(confirm)
        XCTAssertTrue(confirm.waitForNonExistence(timeout: 8))
        presentFile(in: app)
        let match = app.buttons["transaction-csv-import-row-csv-row-1"].firstMatch
        tap(match)
        XCTAssertTrue(app.buttons["Add as New"].waitForExistence(timeout: 5))
        capture("match-actions", in: app)
        tap(app.buttons["Add as New"])
        XCTAssertTrue(confirm.wait(for: \.isEnabled, toEqual: true, timeout: 5))
        XCTAssertTrue(match.label.localizedCaseInsensitiveContains("Add as new"), match.label)
        capture("separate-insert", in: app)
        tap(app.buttons["transaction-csv-import-cancel"])
    }

    // Oracle gap: the statement controls, review label and saved choice across two file presentations.
    func testQFXSettingsAndRepeatImport() {
        assertStatementImport(fixture: "qfx", title: "Import QFX", family: "ofx", negative: false)
    }

    // Oracle gap: the XML file route, CAMT controls and saved choice on the duplicate review.
    func testCAMTSettingsAndRepeatImport() {
        assertStatementImport(fixture: "camt", title: "Import CAMT.053", family: "camt", negative: true)
    }

    private func assertStatementImport(fixture: String, title: String, family: String, negative: Bool) {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        openImport(in: app, fixture: fixture, resetDemo: true)
        let header = app.staticTexts.matching(NSPredicate(format: "label == %@", title)).firstMatch
        XCTAssertTrue(header.waitForExistence(timeout: 10))
        let row = app.buttons["transaction-csv-import-row-\(family)-row-1"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        XCTAssertTrue(row.label.contains("Sample Market"), row.label)
        assertSampleAmount(row.label, negative: negative)

        tap(app.buttons["transaction-csv-import-settings"])
        let swapID = "\(family)-settings-swap"
        XCTAssertTrue(app.switches[swapID].firstMatch.waitForExistence(timeout: 5))
        let fallback = app.switches["ofx-settings-fallback"].firstMatch
        if family == "ofx" {
            XCTAssertTrue(fallback.waitForExistence(timeout: 5))
            XCTAssertEqual(fallback.value as? String, "1")
        } else {
            XCTAssertFalse(fallback.exists)
        }
        XCTAssertTrue(app.switches["csv-settings-merge"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["csv-settings-date-format"].exists)
        XCTAssertFalse(app.buttons["csv-settings-field-date"].exists)
        XCTAssertFalse(app.switches["csv-settings-header"].exists)
        XCTAssertFalse(app.switches["csv-settings-clear"].exists)
        toggle(swapID, on: true, in: app)
        capture("\(fixture)-settings", in: app)
        tap(app.buttons["csv-settings-review"])
        XCTAssertTrue(row.waitForExistence(timeout: 8))
        XCTAssertTrue(row.label.contains("Sample Memo"), row.label)
        // The old payee is now visible as the saved note below the new payee.
        XCTAssertTrue(row.label.range(of: "Sample Memo.*Sample Market", options: .regularExpression) != nil, row.label)
        assertSampleAmount(row.label, negative: negative)
        capture("\(fixture)-review", in: app)
        assertRepeatImport(in: app, row: row, fixture: fixture, swapID: swapID, negative: negative)
    }

    // Oracle gap: QIF settings rebuild the review and survive reopening the same file.
    func testQIFSettingsAndRepeatImport() {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        openImport(in: app, fixture: "qif", resetDemo: true)
        let title = app.staticTexts.matching(NSPredicate(format: "label == 'Import QIF'")).firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 10))
        let row = app.buttons["transaction-csv-import-row-qif-row-1"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        XCTAssertTrue(row.label.contains("Sample Market"), row.label)
        assertSampleAmount(row.label, negative: false)

        tap(app.buttons["transaction-csv-import-settings"])
        let preview = app.descendants(matching: .any)["csv-settings-date-preview"].firstMatch
        XCTAssertTrue(preview.waitForExistence(timeout: 5))
        XCTAssertTrue(preview.label.contains("01/19/2026"), preview.label)
        XCTAssertFalse(app.buttons["csv-settings-field-date"].exists)
        XCTAssertFalse(app.buttons["csv-settings-amount-mode"].exists)
        XCTAssertFalse(app.switches["csv-settings-header"].exists)
        XCTAssertFalse(app.switches["csv-settings-clear"].exists)
        XCTAssertFalse(app.switches["csv-settings-merge"].exists)
        toggle("csv-settings-flip", on: true, in: app)
        toggle("qif-settings-swap", on: true, in: app)
        capture("qif-settings", in: app)
        tap(app.buttons["csv-settings-review"])
        XCTAssertTrue(row.waitForExistence(timeout: 8))
        XCTAssertTrue(row.label.contains("Sample Memo"), row.label)
        // The old payee is now visible as the saved note below the new payee.
        XCTAssertTrue(row.label.range(of: "Sample Memo.*Sample Market", options: .regularExpression) != nil, row.label)
        assertSampleAmount(row.label, negative: true)
        capture("qif-review", in: app)
        assertRepeatImport(in: app, row: row, fixture: "qif", swapID: "qif-settings-swap", negative: true)
    }

    private func assertRepeatImport(
        in app: XCUIApplication, row: XCUIElement, fixture: String, swapID: String, negative: Bool
    ) {
        let confirm = app.buttons["transaction-csv-import-confirm"]
        tap(confirm)
        XCTAssertTrue(confirm.waitForNonExistence(timeout: 8))
        // Both progress and failure replace the review. Wait for the account
        // to be interactive again before trying to present a second file.
        XCTAssertTrue(app.buttons["Account Actions"].wait(for: \.isHittable, toEqual: true, timeout: 8))
        XCTAssertFalse(app.staticTexts["Could Not Import"].exists)

        presentFile(in: app)
        XCTAssertTrue(row.waitForExistence(timeout: 8))
        XCTAssertTrue(row.label.contains("Duplicate, unchanged"), row.label)
        XCTAssertTrue(row.label.contains("Sample Memo"), row.label)
        assertSampleAmount(row.label, negative: negative)
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        XCTAssertFalse(confirm.isEnabled)
        capture("\(fixture)-repeat", in: app)
        tap(app.buttons["transaction-csv-import-settings"])
        let swap = app.switches[swapID].firstMatch
        XCTAssertTrue(swap.waitForExistence(timeout: 5))
        XCTAssertEqual(swap.value as? String, "1")
        tap(app.buttons["csv-settings-cancel"])
        tap(app.buttons["transaction-csv-import-cancel"])
    }

    private func openImport(in app: XCUIApplication, fixture: String, resetDemo: Bool = false, accessibility: Bool = false) {
        app.launchArguments = ["-actualist-demo", "-actualist-screen", "accounts/csv-import-fixture/\(fixture)"]
        if resetDemo { app.launchArguments.append("-actualist-replace-demo-for-ui-testing") }
        if accessibility {
            app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityM"]
        }
        app.launch()
        XCTAssertTrue(app.navigationBars["Accounts"].waitForExistence(timeout: 15))
        let checking = app.usesCompactLayout
            ? app.buttons["account-row-checking"]
            : app.collectionViews["Sidebar"].staticTexts["Everyday Checking"]
        tap(checking)
        XCTAssertTrue(app.navigationBars["Everyday Checking"].waitForExistence(timeout: 8))
        presentFile(in: app)
    }

    private func presentFile(in app: XCUIApplication) {
        tap(app.buttons["Account Actions"])
        tap(app.buttons["account-import-export-menu"])
        // The Duo submenu exposes the visible button label without its identifier.
        tap(app.buttons.matching(NSPredicate(
            format: "identifier == %@ OR label == %@", "account-import-csv", "Import Transactions…"
        )).firstMatch)
    }

    private func reviewThenCancel(in app: XCUIApplication, negative: Bool, capture name: String) {
        tap(app.buttons["csv-settings-review"])
        assertPreview(in: app, negative: negative, capture: name)
        let settings = app.buttons["transaction-csv-import-settings"]
        tap(settings)
        tap(app.buttons["csv-settings-cancel"])
        assertPreview(in: app, negative: negative)
        tap(app.buttons["transaction-csv-import-cancel"])
        XCTAssertTrue(settings.waitForNonExistence(timeout: 5))
    }

    private func assertPreview(in app: XCUIApplication, negative: Bool, capture name: String? = nil) {
        let settings = app.buttons["transaction-csv-import-settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 10))
        XCTAssertTrue(settings.isHittable, "Import Settings must be visible without scrolling.")
        let row = app.buttons["transaction-csv-import-row-csv-row-1"]
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        let label = row.label
        XCTAssertTrue(label.contains("Sample Market"), label)
        assertSampleAmount(label, negative: negative)
        if let name {
            if !row.isHittable {
                capture("\(name)-top", in: app)
                let scroll = app.scrollViews.containing(.button, identifier: row.identifier).firstMatch
                for _ in 0..<3 where !row.isHittable { scroll.swipeUp() }
                XCTAssertTrue(row.isHittable)
                capture(name, in: app)
                if !settings.isHittable { scroll.swipeDown() }
            } else {
                capture(name, in: app)
            }
        }
    }

    private func assertSampleAmount(_ label: String, negative: Bool) {
        XCTAssertTrue(label.contains("42.37") || label.contains("42,37"), label)
        let minus = label.range(of: #"[-−]\s*(?:US)?\$?\s*42[.,]37"#, options: .regularExpression)
        XCTAssertEqual(minus != nil, negative, label)
    }

    private func toggle(_ identifier: String, on: Bool, in app: XCUIApplication) {
        let control = app.switches[identifier].firstMatch
        XCTAssertTrue(control.scrollClearOfScreenEdges(in: app))
        XCTAssertEqual(control.value as? String, on ? "0" : "1")
        // A Form toggle can expose its whole row as the switch.
        control.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 0.5))
            .withOffset(CGVector(dx: -30, dy: 0)).tap()
        let changed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", on ? "1" : "0"), object: control)
        XCTAssertEqual(XCTWaiter.wait(for: [changed], timeout: 5), .completed)
    }

    private func tap(_ element: XCUIElement) {
        XCTAssertTrue(element.waitForExistence(timeout: 8))
        element.tap()
    }

    private func capture(_ name: String, in app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "csv-import-\(name)"
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
