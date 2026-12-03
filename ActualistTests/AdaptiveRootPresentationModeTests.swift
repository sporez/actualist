import XCTest
import SwiftUI
@testable import Actualist

final class AdaptiveRootPresentationModeTests: XCTestCase {
    func testCompactModeForNarrowWindow() {
        XCTAssertEqual(AdaptiveRootPresentationMode.mode(for: 791), .compact)
    }

    func testSidebarModeForWideWindow() {
        XCTAssertEqual(AdaptiveRootPresentationMode.mode(for: 792), .sidebar)
    }

    func testSidebarWidthFollowsWidestLabelWithinBounds() {
        let chrome = AdaptiveSidebarWidth.padRowChrome
        XCTAssertEqual(AdaptiveSidebarWidth.ideal(forLabelWidth: 180), 180 + chrome)
        XCTAssertEqual(AdaptiveSidebarWidth.ideal(forLabelWidth: 180.2), 181 + chrome)
        XCTAssertEqual(AdaptiveSidebarWidth.ideal(forLabelWidth: 40), AdaptiveSidebarWidth.minimum)
        XCTAssertEqual(AdaptiveSidebarWidth.ideal(forLabelWidth: 600), AdaptiveSidebarWidth.maximum)
    }

    func testPhoneSidebarAllowsForItsLargerRowPadding() {
        let phone = AdaptiveSidebarWidth.phoneRowChrome
        XCTAssertGreaterThan(phone, AdaptiveSidebarWidth.padRowChrome)
        XCTAssertEqual(AdaptiveSidebarWidth.ideal(forLabelWidth: 178, rowChrome: phone), 178 + phone)
        XCTAssertEqual(AdaptiveSidebarWidth.ideal(forLabelWidth: 600, rowChrome: phone), AdaptiveSidebarWidth.maximum)
    }

    func testPadSidebarWidthLeavesRoomForTwoMonthsInPortrait() {
        // A 13-inch iPad at the default text size has about 2 pt to spare.
        let sidebar = AdaptiveSidebarWidth.ideal(forLabelWidth: 177)
        let metrics = BudgetLayoutMetrics.resolve(BudgetLayoutInputs(
            rootWidth: 1032,
            budgetDetailWidth: 1032 - sidebar - 10,
            dynamicTypeScale: DynamicTypeSize.large.budgetLayoutScale
        ))
        XCTAssertEqual(metrics.visibleMonthCount, 2)
    }

    func testSidebarWidthFallsBackBeforeLabelsAreMeasured() {
        XCTAssertEqual(AdaptiveSidebarWidth.ideal(forLabelWidth: 0), BudgetLayoutMetrics.defaultSidebarWidth)
        XCTAssertEqual(AdaptiveSidebarWidth.ideal(forLabelWidth: .infinity), BudgetLayoutMetrics.defaultSidebarWidth)
        XCTAssertEqual(AdaptiveSidebarWidth.ideal(forLabelWidth: .nan), BudgetLayoutMetrics.defaultSidebarWidth)
    }

    func testSidebarDestinationsPreserveCompactTabContext() {
        XCTAssertEqual(AdaptiveRootDestination(tab: .budget).appTab, .budget)
        XCTAssertEqual(AdaptiveRootDestination(tab: .spending).appTab, .spending)
        XCTAssertEqual(AdaptiveRootDestination(tab: .accounts).appTab, .accounts)
        XCTAssertEqual(AdaptiveRootDestination(tab: .reports).appTab, .reports)
        XCTAssertNil(AdaptiveRootDestination.settings.appTab)
        XCTAssertEqual(AdaptiveRootDestination.account(.init(id: "account", name: "Checking", offbudget: false, closed: false)).appTab, .accounts)
    }

    func testResizeTransitionPreservesAccountAndMapsSettingsToBudget() {
        let account = ActualAccount(id: "account", name: "Checking", offbudget: false, closed: false)
        XCTAssertEqual(
            AdaptiveRootTransition.selection(for: .sidebar, appTab: .accounts, preserving: .account(account), accountPath: [account]),
            .account(account)
        )
        XCTAssertEqual(
            AdaptiveRootTransition.selection(for: .compact, appTab: .budget, preserving: .settings),
            .budget
        )
        XCTAssertEqual(
            AdaptiveRootTransition.selection(for: .sidebar, appTab: .budget, preserving: .settings),
            .settings
        )
    }

    func testClearedAccountPathOverridesStaleSidebarSelection() {
        let account = ActualAccount(id: "account", name: "Checking", offbudget: false, closed: false)
        XCTAssertEqual(
            AdaptiveRootTransition.selection(for: .sidebar, appTab: .accounts, preserving: .account(account), accountPath: []),
            .accounts
        )
    }

    func testDynamicTypeCanForceCompactRootMode() {
        XCTAssertEqual(
            AdaptiveRootPresentationMode.mode(for: 792, dynamicTypeScale: 1.2),
            .compact
        )
    }

    func testSidebarAccountTitleUsesExistingPrivacyProjection() {
        let account = ActualAccount(id: "account", name: "Private Account Name", offbudget: false, closed: false)
        let destination = AdaptiveRootDestination.account(account)
        XCTAssertEqual(destination.title(privacyEnabled: false), account.name)
        XCTAssertEqual(destination.title(privacyEnabled: true), PrivacyDisplay.sampleName(for: .account, id: account.id))
        XCTAssertNotEqual(destination.title(privacyEnabled: true), account.name)
        XCTAssertEqual(AdaptiveRootDestination.budget.title(privacyEnabled: true), "Budget")
    }

    func testTransitionSelectionKeepsAccountWhenReturningToSidebar() {
        let account = ActualAccount(id: "account", name: "Checking", offbudget: false, closed: false)
        XCTAssertEqual(
            AdaptiveRootTransition.selection(for: .sidebar, appTab: .accounts, preserving: .account(account), accountPath: [account]),
            .account(account)
        )
        XCTAssertEqual(
            AdaptiveRootTransition.selection(for: .compact, appTab: .accounts, preserving: .account(account)),
            .accounts
        )
    }

}
