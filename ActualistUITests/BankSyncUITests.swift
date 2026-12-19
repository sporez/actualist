import XCTest

@MainActor
final class BankSyncUITests: XCTestCase {
    override func setUpWithError() throws { continueAfterFailure = false }

    func testBankSyncIsAvailableWithoutExperimentalSettings() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        for (index, (theme, suffix)) in [("Actual Purple (light)", "light"), ("Actual Purple (dark)", "dark")].enumerated() {
            app.launchArguments = ["-actualist-demo"] + (index == 0 ? ["-actualist-replace-demo-for-ui-testing"] : []) + ["-actualist-screen", "settings/appearance"]
            app.launch()
            XCTAssertTrue(app.navigationBars["Appearance"].waitForExistence(timeout: 15))
            let picker = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Theme'")).firstMatch
            picker.tap()
            app.buttons[theme].tap()
            app.terminate()

            app.launchArguments = ["-actualist-demo", "-actualist-screen", "settings/budget-data/bank-sync"]
            app.launch()
            XCTAssertTrue(app.navigationBars["Bank Sync"].waitForExistence(timeout: 15))
            XCTAssertTrue(app.staticTexts["Provider, Unavailable in demo mode"].waitForExistence(timeout: 5))
            let background = app.switches["Background Bank Sync"]
            XCTAssertTrue(background.exists)
            XCTAssertFalse(background.isEnabled)
            XCTAssertFalse(app.buttons["Sync All"].isEnabled)
            XCTAssertFalse(app.navigationBars["Review Bank Sync"].exists)
            let screenshot = XCTAttachment(screenshot: app.screenshot())
            screenshot.name = "bank-sync-\(suffix)"
            screenshot.lifetime = .keepAlways
            add(screenshot)
            app.terminate()

            app.launchArguments = ["-actualist-demo", "-actualist-screen", "settings/developer"]
            app.launch()
            XCTAssertTrue(app.navigationBars["Developer"].waitForExistence(timeout: 15))
            XCTAssertFalse(app.staticTexts["Experimental Features"].exists)
            XCTAssertFalse(app.switches["Background Bank Sync"].exists)
            let developer = XCTAttachment(screenshot: app.screenshot())
            developer.name = "developer-\(suffix)"
            developer.lifetime = .keepAlways
            add(developer)
            app.terminate()
        }
    }

    /// The demo budget's accounts shown linked to SimpleFIN and Enable Banking through the
    /// screen's DEBUG preview seam (`-actualist-bank-sync-preview`), in light and dark.
    func testBankSyncShowsSimpleFINAndEnableBankingAccounts() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        for (index, (theme, suffix)) in [("Actual Purple (light)", "light"), ("Actual Purple (dark)", "dark")].enumerated() {
            app.launchArguments = ["-actualist-demo"] + (index == 0 ? ["-actualist-replace-demo-for-ui-testing"] : []) + ["-actualist-screen", "settings/appearance"]
            app.launch()
            XCTAssertTrue(app.navigationBars["Appearance"].waitForExistence(timeout: 15))
            app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Theme'")).firstMatch.tap()
            app.buttons[theme].tap()
            app.terminate()

            app.launchArguments = ["-actualist-demo", "-actualist-screen", "settings/budget-data/bank-sync", "-actualist-bank-sync-preview"]
            app.launch()
            XCTAssertTrue(app.navigationBars["Bank Sync"].waitForExistence(timeout: 15))
            XCTAssertTrue(app.staticTexts["Provider, SimpleFIN and Enable Banking"].waitForExistence(timeout: 5))
            XCTAssertTrue(app.switches["Background Bank Sync"].isEnabled)
            XCTAssertTrue(app.buttons["Sync All"].isEnabled)
            XCTAssertFalse(app.staticTexts["SimpleFIN Token"].exists)
            let top = XCTAttachment(screenshot: app.screenshot())
            top.name = "bank-sync-mixed-\(suffix)"
            top.lifetime = .keepAlways
            add(top)

            let reconnect = app.staticTexts["Reconnect in Actual web app"].firstMatch
            for _ in 0..<4 where !reconnect.isHittable {
                app.swipeUp()
            }
            XCTAssertTrue(reconnect.exists)
            XCTAssertTrue(app.staticTexts["Server couldn’t be reached"].exists)
            XCTAssertFalse(app.staticTexts["Failed"].exists)
            let accounts = XCTAttachment(screenshot: app.screenshot())
            accounts.name = "bank-sync-mixed-accounts-\(suffix)"
            accounts.lifetime = .keepAlways
            add(accounts)
            app.terminate()
        }
    }

    func testLinkWalletThroughCreateAccount() throws {
        let app = XCUIApplication()
        XCUIDevice.shared.orientation = .portrait
        for appearance in ["light", "dark"] {
            launchPreview(app, appearance: appearance, screen: "settings/budget-data/bank-sync")
            let start = app.buttons["Link Apple Wallet"]
            XCTAssertTrue(start.waitForExistence(timeout: 10))
            start.tap()
            let cash = app.buttons["Apple Cash"]
            XCTAssertTrue(cash.waitForExistence(timeout: 5))
            let history = app.switches["Include last 14 days"].firstMatch
            XCTAssertTrue(history.waitForExistence(timeout: 5))
            XCTAssertEqual(history.value as? String, "0")
            XCTAssertFalse(app.buttons["Link Accounts"].isEnabled)
            capture(app, "wallet-destinations-\(appearance)")
            cash.tap()
            let occupied = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Everyday Checking'")).firstMatch
            XCTAssertTrue(occupied.waitForExistence(timeout: 5))
            XCTAssertFalse(occupied.isEnabled)
            capture(app, "wallet-menu-\(appearance)")
            createWalletDestination("Wallet Cash", in: app)
            let link = app.buttons["Link Accounts"]
            XCTAssertTrue(link.wait(for: \.isEnabled, toEqual: true, timeout: 8))
            if appearance == "dark" {
                let control = history.switches.firstMatch
                (control.exists ? control : history).tap()
                let enabled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == '1'"), object: history)
                XCTAssertEqual(XCTWaiter.wait(for: [enabled], timeout: 5), .completed)
            }
            XCTAssertEqual(cash.value as? String, "Wallet Cash")
            capture(app, "wallet-link-\(appearance)")
            link.tap()
            let wallet = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Wallet Cash'")).firstMatch
            XCTAssertTrue(wallet.waitForExistence(timeout: 8))
            XCTAssertTrue(wallet.label.contains("Apple Wallet · Never synced"))
            XCTAssertFalse(app.staticTexts["Unlink Apple Wallet first"].exists)

            start.tap()
            let card = app.buttons["Apple Card"]
            XCTAssertTrue(card.waitForExistence(timeout: 5))
            XCTAssertFalse(cash.exists)
            card.tap()
            createWalletDestination("Wallet Card", in: app)
            XCTAssertTrue(link.wait(for: \.isEnabled, toEqual: true, timeout: 8))
            link.tap()
            let linkedCard = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Wallet Card'")).firstMatch
            XCTAssertTrue(linkedCard.waitForExistence(timeout: 8))
            start.tap()
            let prompt = app.alerts["Share another account?"]
            XCTAssertTrue(prompt.waitForExistence(timeout: 5))
            XCTAssertTrue(prompt.buttons["Open Settings"].isEnabled)
            capture(app, "wallet-sharing-\(appearance)")
            prompt.buttons["Cancel"].tap()
            XCTAssertTrue(prompt.waitForNonExistence(timeout: 5))
            XCTAssertTrue(wallet.exists && linkedCard.exists)

            app.buttons["Sync All"].tap()
            let synced = app.buttons.matching(NSPredicate(
                format: "label BEGINSWITH 'Wallet Cash' AND label CONTAINS 'Apple Wallet · Synced'"
            )).firstMatch
            XCTAssertTrue(synced.waitForExistence(timeout: 8))
            capture(app, "wallet-result-\(appearance)")
            // Bind the detail list by index while its link button is visible.
            // An app-wide swipe lands in the Settings column on iPad.
            let list = try XCTUnwrap(app.collectionViews.allElementsBoundByIndex.first {
                $0.buttons["Link Apple Wallet"].exists
            })
            if app.frame.width < 792 {
                let start = list.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.72))
                let end = list.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.32))
                start.press(forDuration: 0.1, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.25)
            }
            capture(app, "wallet-linked-\(appearance)")
            let hint = "Everything already matches."
            let results = list.cells.containing(NSPredicate(
                format: "label == %@ OR label == %@ OR label == %@", hint, "Wallet Cash, \(hint)", "Wallet Card, \(hint)"
            ))
            for _ in 0..<5 where results.count < 2 || !results.element(boundBy: 1).isHittable {
                list.swipeUp()
            }
            capture(app, "wallet-sync-results-\(appearance)")
            XCTAssertEqual(results.count, 2)
            for (index, name) in ["Wallet Cash", "Wallet Card"].enumerated() {
                let row = results.element(boundBy: index)
                XCTAssertTrue(row.isHittable)
                let labels = row.staticTexts.allElementsBoundByIndex.map(\.label)
                XCTAssertTrue(labels.contains("\(name), \(hint)") || (labels.contains(name) && labels.contains(hint)), "\(labels)")
            }
            for _ in 0..<5 where !synced.isHittable { list.swipeDown() }
            synced.tap()
            let unlink = app.buttons["Unlink Apple Wallet"].firstMatch
            XCTAssertTrue(unlink.waitForExistence(timeout: 5))
            XCTAssertTrue(app.staticTexts["Apple Wallet, Apple Cash"].exists)
            XCTAssertTrue(app.staticTexts["Everything already matches."].exists)
            capture(app, "wallet-detail-\(appearance)")
            unlink.tap()
            XCTAssertTrue(unlink.waitForNonExistence(timeout: 5))
            XCTAssertTrue(synced.waitForNonExistence(timeout: 5))
            if app.frame.width >= 792 {
                let remote = app.buttons.matching(NSPredicate(format: "label CONTAINS 'SimpleFIN · Synced'")).firstMatch
                XCTAssertTrue(remote.waitForExistence(timeout: 5))
                remote.tap()
                XCTAssertTrue(app.buttons["Unlink Bank Account"].waitForExistence(timeout: 5))
                capture(app, "remote-detail-\(appearance)")
                app.buttons["Close"].firstMatch.tap()
                XCTAssertTrue(app.buttons["Unlink Bank Account"].waitForNonExistence(timeout: 5))
                let overview = app.collectionViews["Sidebar"].staticTexts["All Accounts"]
                if !overview.isHittable { XCUIDevice.shared.orientation = .landscapeLeft }
                XCTAssertTrue(overview.wait(for: \.isHittable, toEqual: true, timeout: 8))
                overview.tap()
                XCUIDevice.shared.orientation = .portrait
            } else {
                for title in ["Bank Sync", "Budget & Data"] {
                    let back = app.navigationBars[title].buttons["BackButton"]
                    XCTAssertTrue(back.waitForExistence(timeout: 5))
                    back.tap()
                }
                let close = app.buttons["Close Settings"]
                XCTAssertTrue(close.waitForExistence(timeout: 5))
                close.tap()
                let accounts = app.tabBars.buttons["Accounts"]
                XCTAssertTrue(accounts.waitForExistence(timeout: 5))
                accounts.tap()
            }
            XCTAssertTrue(app.navigationBars["Accounts"].waitForExistence(timeout: 8))
            let rows = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'account-row-'"))
            let cardRow = rows.matching(NSPredicate(format: "label BEGINSWITH 'Wallet Card'")).firstMatch
            let cashRow = rows.matching(NSPredicate(format: "label BEGINSWITH 'Wallet Cash'")).firstMatch
            XCTAssertTrue(cardRow.waitForExistence(timeout: 8))
            XCTAssertTrue(cardRow.label.contains("Bank sync healthy"))
            XCTAssertTrue(cashRow.exists)
            XCTAssertFalse(cashRow.label.contains("Bank sync"))
            capture(app, "wallet-unlinked-\(appearance)")
            app.terminate()
        }
    }

    func testBankSyncNowInAccountActions() throws {
        let app = XCUIApplication()
        XCUIDevice.shared.orientation = .portrait
        for appearance in ["light", "dark"] {
            launchPreview(app, appearance: appearance, screen: "accounts")
            XCTAssertTrue(app.navigationBars["Accounts"].waitForExistence(timeout: 15))
            if app.frame.width >= 792 {
                app.collectionViews["Sidebar"].staticTexts["All Accounts"].tap()
            }
            for (id, status) in [("savings", "healthy"), ("credit", "failed")] {
                let row = app.buttons["account-row-\(id)"]
                XCTAssertTrue(row.waitForExistence(timeout: 8))
                XCTAssertTrue(row.label.contains("Bank sync \(status)"), row.label)
            }
            XCTAssertFalse(app.buttons["account-row-checking"].label.contains("Bank sync"))
            capture(app, "wallet-dot-\(appearance)")
            let checking = app.frame.width >= 792
                ? app.collectionViews["Sidebar"].staticTexts["Everyday Checking"]
                : app.buttons["account-row-checking"]
            XCTAssertTrue(checking.waitForExistence(timeout: 8))
            checking.tap()
            let actions = app.buttons["Account Actions"]
            XCTAssertTrue(actions.waitForExistence(timeout: 8))
            actions.tap()
            let sync = app.buttons["account-bank-sync-now"]
            XCTAssertTrue(sync.waitForExistence(timeout: 5))
            XCTAssertEqual(sync.label, "Bank Sync Now")
            XCTAssertTrue(app.buttons["Reconcile"].exists)
            capture(app, "account-bank-sync-\(appearance)")
            sync.tap()
            let result = app.alerts["Bank Sync"]
            XCTAssertTrue(result.waitForExistence(timeout: 8))
            XCTAssertTrue(result.staticTexts["Added 2 transactions"].exists)
            result.buttons["OK"].tap()
            app.terminate()
        }
    }

    private func createWalletDestination(_ title: String, in app: XCUIApplication) {
        app.buttons["Create Account"].firstMatch.tap()
        let name = app.textFields["Checking"]
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.tap()
        name.typeText(title)
        app.buttons["Create Account"].firstMatch.tap()
    }

    private func launchPreview(_ app: XCUIApplication, appearance: String, screen: String) {
        app.launchArguments = [
            "-actualist-demo", "-actualist-replace-demo-for-ui-testing", "-actualist-screen", "settings/appearance"
        ]
        app.launch()
        XCTAssertTrue(app.navigationBars["Appearance"].waitForExistence(timeout: 15))
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Theme'")).firstMatch.tap()
        app.buttons["Actual Purple (\(appearance))"].tap()
        app.terminate()
        app.launchArguments = ["-actualist-demo", "-actualist-screen", screen, "-actualist-bank-sync-preview"]
        app.launch()
    }

    private func capture(_ app: XCUIApplication, _ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
}
