import XCTest
import UIKit

@MainActor
final class IPadReviewUITests: XCTestCase {
    override func setUpWithError() throws { continueAfterFailure = false }

    /// The first launch of each test resets the demo and preferences; later launches keep them.
    private var hasReplacedDemo = false

    @MainActor
    func testWideTemplatePreviewSwitchesAndAppliesSelectedMode() throws {
        XCUIDevice.shared.orientation = .landscapeLeft
        let app = launch()
        try requireWide(app)
        XCTAssertTrue(app.scrollViews["budget-grid"].waitForExistence(timeout: 10))
        let monthActions = app.buttons.matching(
            NSPredicate(format: "label CONTAINS 'month actions'")
        ).firstMatch
        XCTAssertTrue(monthActions.waitForExistence(timeout: 5))
        monthActions.tap()
        let overwrite = app.buttons["Apply Template Overwrite"]
        XCTAssertTrue(overwrite.waitForExistence(timeout: 5))
        overwrite.tap()

        let confirm = app.buttons["template-apply-confirm"]
        XCTAssertTrue(app.staticTexts["Needed"].waitForExistence(timeout: 10))
        XCTAssertEqual(confirm.label, "Apply Template Overwrite")
        app.buttons["Fill Empty"].tap()
        XCTAssertEqual(confirm.label, "Apply Template")
        app.buttons["Overwrite"].tap()
        XCTAssertEqual(confirm.label, "Apply Template Overwrite")
        XCTAssertTrue(app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier BEGINSWITH 'template-preview-category-'")
        ).firstMatch.waitForExistence(timeout: 5))
        attachScreenScreenshot(named: "review-wide-template-overwrite")
        let tile = app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier BEGINSWITH 'template-preview-category-'")
        ).firstMatch
        tile.tap()
        let skipped = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value == 'Skipped'"), object: tile.descendants(matching: .any)["template-review-tile-name"]
        )
        XCTAssertEqual(XCTWaiter().wait(for: [skipped], timeout: 5), .completed)
        let enabled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isEnabled == true"), object: confirm)
        XCTAssertEqual(XCTWaiter().wait(for: [enabled], timeout: 10), .completed)
        attachScreenScreenshot(named: "review-wide-template-skipped-tile")
        confirm.tap()
        XCTAssertTrue(confirm.waitForNonExistence(timeout: 10))
    }

    @MainActor
    func testWideSpendingHasOneAddTransactionButtonThatOpensTheEditor() throws {
        XCUIDevice.shared.orientation = .landscapeLeft
        let app = launch(screen: "spending")
        try requireWide(app)
        let add = app.buttons.matching(NSPredicate(format: "label == 'Add Transaction'"))
        XCTAssertTrue(add.firstMatch.waitForExistence(timeout: 15))
        XCTAssertEqual(add.count, 1, "Wide Spending must have a single toolbar owner for Add Transaction")
        add.firstMatch.tap()
        let editor = app.navigationBars["Add Transaction"]
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        attachScreenScreenshot(named: "review-wide-spending-add-transaction")
        waitForAmountInput(in: app)
        dismissNumberPadPopover(in: app, editor: editor)
        app.buttons["transaction-editor-close"].tap()
        XCTAssertTrue(editor.waitForNonExistence(timeout: 5))
    }

    @MainActor
    func testBudgetGridIdentifierIsOnlyOnTheGridNotItsHeaderPills() throws {
        XCUIDevice.shared.orientation = .landscapeLeft
        let app = launch()
        try requireWide(app)
        XCTAssertTrue(app.scrollViews["budget-grid"].waitForExistence(timeout: 10))
        let carriers = app.descendants(matching: .any).matching(identifier: "budget-grid")
        XCTAssertEqual(carriers.count, 1, "budget-grid leaked onto: \(carriers.allElementsBoundByIndex.map(\.debugDescription))")
    }

    @MainActor
    func testSidebarAccountsOverviewClearsPreviousAccount() throws {
        XCUIDevice.shared.orientation = .landscapeLeft
        let app = launch()
        try requireWide(app)
        let sidebar = app.collectionViews["Sidebar"]
        for name in ["Everyday Checking", "High-Yield Savings"] {
            let account = sidebar.staticTexts[name]
            XCTAssertTrue(account.waitForExistence(timeout: 10))
            account.tap()
            let opened = app.navigationBars[name].waitForExistence(timeout: 5)
            if !opened {
                attachScreenScreenshot(named: "review-account-navigation-failure")
                let hierarchy = XCTAttachment(string: app.debugDescription)
                hierarchy.lifetime = .keepAlways
                add(hierarchy)
            }
            XCTAssertTrue(opened)
            sidebar.staticTexts["All Accounts"].tap()
            XCTAssertTrue(app.navigationBars["Accounts"].waitForExistence(timeout: 5))
            XCTAssertTrue(app.buttons["Add Account"].isHittable)
        }
        attachScreenScreenshot(named: "review-accounts-overview")
    }

    @MainActor
    func testDisplaySizeChangesWideRowsAndCapacity() throws {
        XCUIDevice.shared.orientation = .landscapeLeft
        var heights: [CGFloat] = []
        for (index, name) in ["dense", "compact", "comfortable", "large"].enumerated() {
            let settings = launch(screen: "settings/appearance")
            try requireWide(settings)
            XCTAssertTrue(settings.navigationBars["Appearance"].waitForExistence(timeout: 10))
            let slider = settings.sliders.firstMatch
            XCTAssertTrue(slider.waitForExistence(timeout: 5))
            slider.adjust(toNormalizedSliderPosition: CGFloat(index) / 3)
            let settled = XCTNSPredicateExpectation(
                predicate: NSPredicate(format: "value == %@", "\(index)"),
                object: slider
            )
            XCTAssertEqual(
                XCTWaiter.wait(for: [settled], timeout: 5), .completed,
                "Slider stayed at \(String(describing: slider.value)), wanted \(index)"
            )
            settings.terminate()
            let app = launch()
            XCTAssertTrue(app.scrollViews["budget-grid"].waitForExistence(timeout: 10))
            let amount = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'assigned-'")).firstMatch
            XCTAssertTrue(amount.waitForExistence(timeout: 5))
            heights.append(amount.frame.height)
            attachScreenScreenshot(named: "review-wide-density-\(name)")
            app.scrollViews["budget-grid"].swipeUp()
            attachScreenScreenshot(named: "review-wide-density-\(name)-bottom")
            app.terminate()
        }
        XCTAssertTrue(zip(heights, heights.dropFirst()).allSatisfy { $0 < $1 }, "Row heights: \(heights)")
        let settings = launch(screen: "settings/appearance")
        settings.sliders.firstMatch.adjust(toNormalizedSliderPosition: 1 / 3)
    }

    @MainActor
    func testAssignmentDraftSurvivesNativeResizeBothWays() throws {
        XCUIDevice.shared.orientation = .landscapeLeft
        let app = launch()
        try requireWide(app)
        let window = app.windows.firstMatch
        let originalWidth = window.frame.width
        XCTAssertTrue(app.scrollViews["budget-grid"].waitForExistence(timeout: 10))
        let cells = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'assigned-'")).allElementsBoundByIndex
        let months = Set(cells.map { String($0.identifier.dropFirst(9).prefix(7)) }).sorted()
        let month = try XCTUnwrap(months.last)
        let cell = try XCTUnwrap(cells.first { $0.identifier.contains(month) })
        let identity = cell.identifier
        cell.tap()
        XCTAssertTrue(app.buttons["Save budgeted amount"].waitForExistence(timeout: 5))
        app.buttons["7"].tap()
        restoreWindowOnTeardown(window, width: originalWidth)
        try narrow(window, app: app)
        XCTAssertTrue(app.buttons["Save budgeted amount"].waitForExistence(timeout: 5))
        attachScreenScreenshot(named: "review-assignment-compact-retained")
        restore(window, width: originalWidth)
        XCTAssertTrue(app.buttons["Save budgeted amount"].waitForExistence(timeout: 8))
        attachScreenScreenshot(named: "review-assignment-wide-retained")
        app.buttons["Save budgeted amount"].tap()
        XCTAssertTrue(app.buttons["Save budgeted amount"].waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.buttons[identity].label.contains("0.07"))
    }

    @MainActor
    func testAssignmentDraftSurvivesItsMonthLeavingSidebarGrid() throws {
        XCUIDevice.shared.orientation = .landscapeLeft
        let app = launch()
        try requireWide(app)
        let window = app.windows.firstMatch
        let originalWidth = window.frame.width
        XCTAssertTrue(app.scrollViews["budget-grid"].waitForExistence(timeout: 10))
        let cells = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'assigned-'"))
            .allElementsBoundByIndex
        let months = Set(cells.map { String($0.identifier.dropFirst(9).prefix(7)) }).sorted()
        XCTAssertGreaterThan(months.count, 1)
        let month = try XCTUnwrap(months.last)
        let cell = try XCTUnwrap(cells.first { $0.identifier.contains(month) && $0.isHittable })
        let identity = cell.identifier
        cell.tap()
        XCTAssertTrue(app.buttons["Save budgeted amount"].waitForExistence(timeout: 5))
        app.buttons["7"].tap()
        restoreWindowOnTeardown(window, width: originalWidth)
        var removed = false
        for _ in 0..<8 where !removed {
            XCTAssertTrue(resize(window, by: -60))
            XCTAssertGreaterThanOrEqual(window.frame.width, 792)
            XCTAssertTrue(app.buttons["Save budgeted amount"].waitForExistence(timeout: 5))
            removed = !app.buttons[identity].exists
        }
        XCTAssertTrue(removed)
        attachScreenScreenshot(named: "resize-departing-month-draft")
        app.buttons["Save budgeted amount"].tap()
        XCTAssertTrue(app.buttons["Save budgeted amount"].waitForNonExistence(timeout: 5))
        restore(window, width: originalWidth)
        XCTAssertTrue(app.buttons[identity].waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons[identity].label.contains("0.07"))
    }

    @MainActor
    func testAccountEditorAndNestedPickerSurviveNativeResize() throws {
        XCUIDevice.shared.orientation = .landscapeLeft
        let app = launch()
        try requireWide(app)
        let window = app.windows.firstMatch
        let originalWidth = window.frame.width
        let checking = app.collectionViews["Sidebar"].staticTexts["Everyday Checking"]
        XCTAssertTrue(checking.waitForExistence(timeout: 10))
        checking.tap()
        app.buttons["Add Transaction"].tap()
        let editor = app.navigationBars["Add Transaction"]
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        app.typeText("1234")
        dismissNumberPadPopover(in: app, editor: editor)
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Category'")).firstMatch.tap()
        let picker = app.navigationBars["Category"]
        XCTAssertTrue(picker.waitForExistence(timeout: 5))
        restoreWindowOnTeardown(window, width: originalWidth)
        try narrow(window, app: app, expectsTabs: false)
        XCTAssertTrue(picker.waitForExistence(timeout: 5))
        attachScreenScreenshot(named: "review-editor-picker-compact")
        picker.buttons.firstMatch.tap()
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS '12.34'")).firstMatch.exists)
        restore(window, width: originalWidth)
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS '12.34'")).firstMatch.exists)
        attachScreenScreenshot(named: "review-editor-wide-retained")
        // The draft has edits, so closing asks before discarding them.
        editor.buttons.firstMatch.tap()
        let discard = app.buttons["Discard Changes"]
        XCTAssertTrue(discard.waitForExistence(timeout: 5))
        discard.tap()
        XCTAssertTrue(editor.waitForNonExistence(timeout: 5))
    }

    @MainActor
    func testWidgetBudgetRoutesLeaveSidebarSettings() throws {
        XCUIDevice.shared.orientation = .landscapeLeft
        let appIdentifier = try UITestAppIdentity.appIdentifier
        for (path, title) in [("action/history", "History"), ("action/uncategorized", "Uncategorized"), ("category/rent?month=2026-09", "Rent")] {
            let app = launch(screen: "settings")
            try requireWide(app)
            XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 10))
            let routeURL = try XCTUnwrap(URL(string: "\(appIdentifier)://" + path))
            XCUIDevice.shared.system.open(routeURL)
            if title == "Rent" {
                XCTAssertTrue(app.buttons["Close Category Details"].waitForExistence(timeout: 10))
            } else {
                XCTAssertTrue(app.staticTexts[title].waitForExistence(timeout: 10))
            }
            attachScreenScreenshot(named: "review-settings-route-\(title)")
            app.terminate()
        }
    }

    @MainActor
    func testCompactCategoryEditorCanOpenAtRoot() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = launch()
        guard app.frame.width < 792 else { throw XCTSkip("Requires compact portrait width") }
        let category = app.buttons["budget-category-rent"]
        XCTAssertTrue(category.waitForExistence(timeout: 10))
        category.tap()
        app.buttons["Details"].tap()
        XCTAssertTrue(app.buttons["Add Transaction"].waitForExistence(timeout: 5))
        app.navigationBars.buttons["Add Transaction"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Add Transaction"].waitForExistence(timeout: 5))
        app.typeText("1234")
        attachScreenScreenshot(named: "review-compact-category-editor")
    }

    @MainActor
    func testAccountEditorAndPickerSurviveCompactRotation() throws {
        XCUIDevice.shared.orientation = .landscapeLeft
        let app = launch()
        try requireWide(app)
        guard app.frame.height < 792 else { throw XCTSkip("Requires the pinned small iPad") }
        let checking = app.collectionViews["Sidebar"].staticTexts["Everyday Checking"]
        XCTAssertTrue(checking.waitForExistence(timeout: 10))
        checking.tap()
        app.buttons["Add Transaction"].tap()
        let editor = app.navigationBars["Add Transaction"]
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        app.typeText("1234")
        dismissNumberPadPopover(in: app, editor: editor)
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Category'")).firstMatch.tap()
        let picker = app.navigationBars["Category"]
        XCTAssertTrue(picker.waitForExistence(timeout: 5))
        XCUIDevice.shared.orientation = .portrait
        XCTAssertLessThan(app.frame.width, 792)
        XCTAssertTrue(picker.waitForExistence(timeout: 5))
        attachScreenScreenshot(named: "review-account-picker-compact-rotation")
        picker.buttons.firstMatch.tap()
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS '12.34'")).firstMatch.exists)
        XCUIDevice.shared.orientation = .landscapeLeft
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        attachScreenScreenshot(named: "review-account-editor-restored-rotation")
        closeEditorDiscardingTypedAmount(editor, in: app)
        XCTAssertTrue(app.navigationBars["Everyday Checking"].waitForExistence(timeout: 5))
        XCUIDevice.shared.orientation = .portrait
        XCTAssertTrue(app.navigationBars["Everyday Checking"].waitForExistence(timeout: 8))
        XCUIDevice.shared.orientation = .landscapeLeft
        XCTAssertTrue(app.navigationBars["Everyday Checking"].waitForExistence(timeout: 8))
        app.collectionViews["Sidebar"].staticTexts["All Accounts"].tap()
        XCTAssertTrue(app.navigationBars["Accounts"].waitForExistence(timeout: 5))
    }

    @MainActor private func launch(screen: String = "budget") -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-actualist-demo"]
        if !hasReplacedDemo {
            app.launchArguments.append("-actualist-replace-demo-for-ui-testing")
            hasReplacedDemo = true
        }
        app.launchArguments += ["-actualist-screen", screen]
        app.launch()
        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 5))
        return app
    }

    private func requireWide(_ app: XCUIApplication) throws {
        // The window is still rotating right after launch on iPad, so wait for
        // the landscape width before concluding the window is compact.
        if UIDevice.current.userInterfaceIdiom == .pad {
            let wide = NSPredicate { _, _ in app.frame.width >= 792 }
            _ = XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: wide, object: nil)], timeout: 5)
        }
        guard app.frame.width >= 792 else { throw XCTSkip("Requires a wide iPad window") }
    }

    private func narrow(_ window: XCUIElement, app: XCUIApplication, expectsTabs: Bool = true) throws {
        for index in 0..<20 where window.frame.width >= 792 {
            if !resize(window, by: -60) {
                if index == 0 { throw XCTSkip("Native window resize unavailable") }
                XCTFail("Native resize stopped before compact mode")
                return
            }
        }
        XCTAssertLessThan(window.frame.width, 792)
        if expectsTabs { XCTAssertTrue(app.tabBars.firstMatch.waitForExistence(timeout: 8)) }
    }

    /// `defer` does not run when an XCTest assertion aborts the test, which left
    /// the iPad window narrow and made every later wide test skip or fail.
    private func restoreWindowOnTeardown(_ window: XCUIElement, width: CGFloat) {
        addTeardownBlock { @MainActor [self] in restore(window, width: width) }
    }

    private func restore(_ window: XCUIElement, width: CGFloat) {
        for _ in 0..<20 where window.frame.width < width - 24 {
            if !resize(window, by: 60) { break }
        }
    }

    private func resize(_ window: XCUIElement, by delta: CGFloat) -> Bool {
        let width = window.frame.width
        let handle = window.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 1)).withOffset(CGVector(dx: -8, dy: -8))
        handle.press(forDuration: 0.5, thenDragTo: handle.withOffset(CGVector(dx: delta, dy: 0)))
        let predicate = NSPredicate { _, _ in abs(window.frame.width - width) > 20 }
        return XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: predicate, object: nil)], timeout: 5) == .completed
    }
}
