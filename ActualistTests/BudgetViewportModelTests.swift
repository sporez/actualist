import Foundation
import Testing
@testable import Actualist

@MainActor
struct BudgetViewportModelTests {
    @Test func monthArithmeticCrossesYearBoundaries() {
        #expect(BudgetViewportModel.monthID("2026-12", offsetBy: 1) == "2027-01")
        #expect(BudgetViewportModel.monthID("2027-01", offsetBy: -1) == "2026-12")
    }

    @Test func seededAnchorPresentsWithoutReadingItAgain() async throws {
        let repository = BudgetViewportTestRepository()
        let anchor = BudgetViewportFixtures.loaded("2026-07")
        await repository.set(anchor)
        let model = BudgetViewportModel(repository: repository)
        let compact = BudgetViewModel(initialMonth: anchor, initialBudgetID: "budget")

        await model.adoptCompactState(compact, budgetID: "budget", seed: anchor)

        #expect(model.anchorMonth == "2026-07")
        #expect(model.snapshot(for: "2026-07") == anchor)
        #expect(await repository.budgetMonthReadCount(for: "2026-07") == 0)
    }

    @Test func activatingAPresentedWorkspaceHydratesTheMissingMonthsAndLeavesTheFirstColumnSelected() async throws {
        let repository = BudgetViewportTestRepository()
        let anchor = BudgetViewportFixtures.loaded("2026-07")
        await repository.set(anchor)
        await repository.set(BudgetViewportFixtures.loaded("2026-08"))
        await repository.set(BudgetViewportFixtures.loaded("2026-09"))
        let model = BudgetViewportModel(repository: repository)
        let compact = BudgetViewModel(initialMonth: anchor, initialBudgetID: "budget")
        await model.adoptCompactState(compact, budgetID: "budget", seed: anchor)

        await model.activate(budgetID: "budget", monthCount: 3)

        #expect(model.visibleMonths == ["2026-07", "2026-08", "2026-09"])
        #expect(model.snapshot(for: "2026-09") != nil)
        // The seeded first column is read once more so the shared selection
        // (Templates, Shortcuts) ends on it rather than on the last column.
        #expect(await repository.budgetMonthReadCount(for: "2026-07") == 1)
        #expect(await repository.budgetMonthReadCount(for: "2026-08") == 1)
        #expect(await repository.budgetMonthReadCount(for: "2026-09") == 1)
        #expect(await repository.lastSelectedMonth == "2026-07")
    }

    @Test func anUnseededWorkspaceHandoffReadsTheAnchorOnceBeforeHydratingOtherMonths() async throws {
        let repository = BudgetViewportTestRepository()
        let anchor = BudgetViewportFixtures.loaded("2026-07")
        await repository.set(anchor)
        await repository.set(BudgetViewportFixtures.loaded("2026-08"))
        let model = BudgetViewportModel(repository: repository)
        let compact = BudgetViewModel(initialMonth: anchor, initialBudgetID: "budget")

        await model.adoptCompactState(compact, budgetID: "budget")
        await model.activate(budgetID: "budget", monthCount: 2)

        #expect(model.snapshot(for: "2026-07") == anchor)
        #expect(model.snapshot(for: "2026-08") != nil)
        #expect(await repository.budgetMonthReadCount(for: "2026-07") == 2)
        #expect(await repository.lastSelectedMonth == "2026-07")
    }

    @Test func viewportCountIsClampedAndVisibleMonthsStayAnchored() {
        let model = BudgetViewportModel(repository: ViewportTestRepository())
        model.setResolvedMonthCount(9)
        #expect(model.resolvedMonthCount == 5)
        #expect(model.visibleMonths.isEmpty)
    }

    @Test func todayButtonShowsOnlyWhileTheAnchorIsNotTheCurrentMonth() async throws {
        let repository = BudgetViewportTestRepository()
        await repository.set(BudgetViewportFixtures.loaded("2026-07"))
        await repository.set(BudgetViewportFixtures.loaded("2026-08"))
        let today = try #require(TestLocalDay.calendar.date(from: DateComponents(year: 2026, month: 8, day: 15, hour: 12)))
        let model = BudgetViewportModel(repository: repository, now: { today })
        #expect(!model.showsJumpToCurrentMonth)

        await model.load(budgetID: "budget", anchorMonth: "2026-07")
        #expect(model.showsJumpToCurrentMonth)

        await model.jumpToCurrentMonth()
        #expect(model.anchorMonth == "2026-08")
        #expect(!model.showsJumpToCurrentMonth)
    }

    @Test func hardwareInputUsesCurrencyMinorUnitScale() {
        #expect(BudgetAssignmentHardwareInput.minorDigits(for: "12.34", currency: .usd) == "1234")
        #expect(BudgetAssignmentHardwareInput.minorDigits(for: "12", currency: .jpy) == "12")
        #expect(BudgetAssignmentHardwareInput.action(for: "\t") == .next)
        #expect(BudgetAssignmentHardwareInput.action(for: "\u{19}") == .previous)
        #expect(BudgetAssignmentHardwareInput.action(for: "1x") == nil)
    }
    @Test func firstVisibleMonthAssignmentRefreshesLaterVisibleSQLiteMonth() async throws {
        let support = LocalFirstActualStoreTests()
        let bundle = try await support.makeOpenedWritableStoreBundle(
            additionalFixtureSQL: "INSERT INTO zero_budgets VALUES (202608, 'groceries', 0, 1);"
        )
        let model = BudgetViewportModel(repository: bundle.store.budget)
        model.setResolvedMonthCount(2)
        await model.load(budgetID: "group-1", anchorMonth: "2026-07")
        let beforeAugust = try #require(model.snapshot(for: "2026-08"))
        #expect(model.snapshot(for: "2026-08") != nil)
        model.beginAssignmentEditing(categoryID: "groceries", month: "2026-07")
        for digit in [1, 0, 0, 0, 0] { model.assignmentWorkflow.appendDigit(digit) }
        #expect(await model.submitAssignment())
        #expect(model.snapshot(for: "2026-07")?.month.categoryGroups
            .flatMap(\.categories).first { $0.id == "groceries" }?.budgeted == 10_000)
        let afterAugust = try #require(model.snapshot(for: "2026-08"))
        let storedAugust = try await bundle.store.readBudgetMonth(
            budgetID: "group-1", month: "2026-08"
        ).month
        #expect(afterAugust.month == storedAugust)
        #expect(beforeAugust.month != afterAugust.month)
    }
}

private struct ViewportTestRepository: BudgetRepositoryProtocol {
    func budgetModeIdentity(budgetID: String) async throws -> BudgetModeIdentity? { nil }

    func applyReviewedBudgetTemplateAndRefresh(
        reviewRevision: BudgetTemplateReviewRevision,
        command: BudgetTemplateCommand,
        budgetID: String,
        month: String,
        didApply: @escaping @MainActor @Sendable () async -> Void
    ) async throws -> LoadedBudgetMonth? {
        throw LocalFirstError.unsupportedWrite
    }

    func readBudgetMonth(budgetID: String, month: String, allowingFallback: Bool) async throws -> LoadedBudgetMonth {
        throw BudgetViewportTestError.unimplemented
    }

    func currentBudgetMonth(budgetID: String, preferredMonth: String) async throws -> LoadedBudgetMonth {
        throw BudgetViewportTestError.unimplemented
    }

    func budgetMonth(budgetID: String, selectedMonth: String) async throws -> LoadedBudgetMonth {
        throw BudgetViewportTestError.unimplemented
    }

    func assignCategoryBudgetAndRefresh(expectedMode: BudgetModeIdentity? = nil, categoryID: String, budgeted: Int, budgetID: String, month: String, actionSource: BudgetActionSource, didAssign: @escaping @MainActor @Sendable () async -> Void) async throws -> LoadedBudgetMonth? {
        throw BudgetViewportTestError.unimplemented
    }

    func setCategoryCarryoverAndRefresh(expectedMode: BudgetModeIdentity? = nil, categoryID: String, carryover: Bool, budgetID: String, startMonth: String, didSetCarryover: @escaping @MainActor @Sendable () async -> Void) async throws -> LoadedBudgetMonth? { throw BudgetViewportTestError.unimplemented }
    func setAllExpenseCategoryCarryoverAndRefresh(expectedMode: BudgetModeIdentity? = nil, carryover: Bool, budgetID: String, startMonth: String) async throws -> LoadedBudgetMonth? { throw BudgetViewportTestError.unimplemented }
    func setCategoryHiddenAndRefresh(categoryID: String, hidden: Bool, budgetID: String, month: String, didUpdate: @escaping @MainActor @Sendable () async -> Void) async throws -> LoadedBudgetMonth? { throw BudgetViewportTestError.unimplemented }
    func setCategoryGroupHiddenAndRefresh(groupID: String, hidden: Bool, budgetID: String, month: String, didUpdate: @escaping @MainActor @Sendable () async -> Void) async throws -> LoadedBudgetMonth? { throw BudgetViewportTestError.unimplemented }
    func applyBudgetTemplateAndRefresh(expectedMode: BudgetModeIdentity? = nil, command: BudgetTemplateCommand, budgetID: String, month: String, didApply: @escaping @MainActor @Sendable () async -> Void) async throws -> LoadedBudgetMonth? { throw BudgetViewportTestError.unimplemented }
    func moveMoneyAndRefresh(expectedMode: BudgetModeIdentity? = nil, commands: [BudgetMoveMoneyCommand], budgetID: String, month: String, actionSource: BudgetActionSource, didMove: @escaping @MainActor @Sendable () async -> Void) async throws -> LoadedBudgetMonth? { throw BudgetViewportTestError.unimplemented }
}

private enum BudgetViewportTestError: Error { case unimplemented }
