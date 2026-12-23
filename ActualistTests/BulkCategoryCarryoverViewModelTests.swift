import Foundation
import Testing
@testable import Actualist

@MainActor
struct BulkCategoryCarryoverViewModelTests {
    @Test func statusIncludesHiddenExpensesAndExcludesIncomeCategories() throws {
        let loaded = makeLoadedMonth(
            expenseCarryover: [false, true, false],
            hiddenExpenseIndex: 1,
            incomeCarryover: true
        )

        let status = BulkCategoryCarryoverStatus(loadedMonth: loaded)

        #expect(status.categoryCount == 3)
        #expect(status.enabledCount == 1)
        #expect(!status.allEnabled)
        #expect(status.canEnableAll)
        #expect(status.canDisableAll)
        #expect(status.detail == "On for 1 of 3 categories")
        #expect(status.monthTitle == "July 2026")

        let none = BulkCategoryCarryoverStatus(
            loadedMonth: makeLoadedMonth(expenseCarryover: [false, false])
        )
        let all = BulkCategoryCarryoverStatus(
            loadedMonth: makeLoadedMonth(expenseCarryover: [true, true])
        )
        #expect(none.detail == "Off for all 2 categories")
        #expect(!none.allEnabled)
        #expect(all.detail == "On for all 2 categories")
        #expect(all.allEnabled)
    }

    @Test func loadThenEnableAllUsesTheLoadedMonthAndAppliesReturnedState() async throws {
        var loaded = makeLoadedMonth(expenseCarryover: [false, true])
        loaded.modeIdentity = BudgetModeIdentity(storageID: "store", table: .tracking, revision: "rev-1")
        var updated = makeLoadedMonth(expenseCarryover: [true, true])
        updated.modeIdentity = loaded.modeIdentity
        let repository = BulkCarryoverRepository(
            loaded: loaded,
            updated: updated
        )
        let model = BulkCategoryCarryoverViewModel()

        await model.load(
            budgetID: "budget",
            preferredMonth: "2026-07",
            repository: repository
        )
        await model.setAll(
            carryover: true,
            budgetID: "budget",
            opening: BudgetActionOpening { 1 },
            repository: repository
        )

        #expect(model.status?.allEnabled == true)
        #expect(model.errorMessage == nil)
        #expect(!model.isApplying)
        let command = try await repository.onlyCommand()
        #expect(command.carryover)
        #expect(command.expectedMode == BudgetModeIdentity(storageID: "store", table: .tracking, revision: "rev-1"))
        #expect(command.budgetID == "budget")
        #expect(command.startMonth == "2026-07")

        let pending = BulkCarryoverRepository(loaded: loaded, updated: updated, refreshPending: true)
        await model.load(budgetID: "budget", preferredMonth: "2026-07", repository: pending)
        await model.setAll(carryover: true, budgetID: "budget", opening: BudgetActionOpening { 1 }, repository: pending)
        #expect(model.status?.allEnabled == true)
        #expect(model.errorMessage == nil)
        #expect(!model.isApplying)
        #expect(await pending.commandCount == 1)
    }

    @Test func failedDisablePreservesTheLoadedStateAndShowsTheError() async {
        let repository = BulkCarryoverRepository(
            loaded: makeLoadedMonth(expenseCarryover: [true, true]),
            updated: makeLoadedMonth(expenseCarryover: [false, false]),
            mutationError: BulkCarryoverTestError.failed
        )
        let model = BulkCategoryCarryoverViewModel()

        await model.load(
            budgetID: "budget",
            preferredMonth: "2026-07",
            repository: repository
        )
        await model.setAll(
            carryover: false,
            budgetID: "budget",
            opening: BudgetActionOpening { 1 },
            repository: repository
        )

        #expect(model.status?.allEnabled == true)
        #expect(model.errorMessage == "Bulk rollover failed")
        #expect(!model.isApplying)
    }

    @Test func modeChangedResultIsRejectedWithoutReplacingTheCurrentStatus() async {
        var loaded = makeLoadedMonth(expenseCarryover: [false, true])
        loaded.modeIdentity = BudgetModeIdentity(storageID: "store", table: .tracking, revision: "rev-1")
        var converted = makeLoadedMonth(expenseCarryover: [true, true])
        converted.modeIdentity = BudgetModeIdentity(storageID: "store", table: .envelope, revision: "rev-2")
        let repository = BulkCarryoverRepository(loaded: loaded, updated: converted)
        let model = BulkCategoryCarryoverViewModel()

        await model.load(budgetID: "budget", preferredMonth: "2026-07", repository: repository)
        await model.setAll(carryover: true, budgetID: "budget", opening: BudgetActionOpening { 1 }, repository: repository)

        guard case .failed(let previous, let message) = model.state else {
            Issue.record("expected a mode-change failure")
            return
        }
        #expect(previous == BulkCategoryCarryoverStatus(loadedMonth: loaded))
        #expect(message == BudgetModeWriteError.budgetChanged.localizedDescription)
    }

    @Test func resetDropsAStaleMutationResult() async {
        let repository = BulkCarryoverRepository(
            loaded: makeLoadedMonth(expenseCarryover: [false, true]),
            updated: makeLoadedMonth(expenseCarryover: [true, true]),
            suspendsMutation: true
        )
        let model = BulkCategoryCarryoverViewModel()
        await model.load(
            budgetID: "budget",
            preferredMonth: "2026-07",
            repository: repository
        )

        let task = Task {
            await model.setAll(
                carryover: true,
                budgetID: "budget",
                opening: BudgetActionOpening { 1 },
                repository: repository
            )
        }
        await repository.waitUntilMutationStarted()
        model.reset()
        await repository.resumeMutation()
        await task.value

        #expect(model.status == nil)
        #expect(model.isLoading)
    }

    private func makeLoadedMonth(
        expenseCarryover: [Bool],
        hiddenExpenseIndex: Int? = nil,
        incomeCarryover: Bool = false
    ) -> LoadedBudgetMonth {
        let expenseCategories = expenseCarryover.enumerated().map { index, carryover in
            makeCategory(
                id: "expense-\(index)",
                isIncome: false,
                hidden: index == hiddenExpenseIndex,
                carryover: carryover,
                groupID: "expenses"
            )
        }
        let incomeCategory = makeCategory(
            id: "income",
            isIncome: true,
            hidden: false,
            carryover: incomeCarryover,
            groupID: "income"
        )
        let groups = [
            makeGroup(id: "expenses", isIncome: false, categories: expenseCategories),
            makeGroup(id: "income", isIncome: true, categories: [incomeCategory])
        ]
        let month = BudgetMonth(
            month: "2026-07",
            incomeAvailable: 0,
            lastMonthOverspent: 0,
            forNextMonth: 0,
            totalBudgeted: 0,
            toBudget: 0,
            fromLastMonth: 0,
            totalIncome: 0,
            totalSpent: 0,
            totalBalance: 0,
            categoryGroups: groups
        )
        return LoadedBudgetMonth(
            availableMonths: ["2026-07"],
            selectedMonth: "2026-07",
            month: month,
            alerts: []
        )
    }

    private func makeGroup(
        id: String,
        isIncome: Bool,
        categories: [BudgetMonthCategory]
    ) -> BudgetMonthCategoryGroup {
        BudgetMonthCategoryGroup(
            id: id,
            name: id,
            isIncome: isIncome,
            hidden: false,
            budgeted: 0,
            spent: 0,
            balance: 0,
            categories: categories
        )
    }

    private func makeCategory(
        id: String,
        isIncome: Bool,
        hidden: Bool,
        carryover: Bool,
        groupID: String
    ) -> BudgetMonthCategory {
        BudgetMonthCategory(
            id: id,
            name: id,
            isIncome: isIncome,
            hidden: hidden,
            groupID: groupID,
            budgeted: 0,
            spent: 0,
            balance: 0,
            carryover: carryover
        )
    }
}

private struct BulkCarryoverCommand: Equatable, Sendable {
    let carryover: Bool
    let expectedMode: BudgetModeIdentity?
    let budgetID: String
    let startMonth: String
}

private enum BulkCarryoverTestError: LocalizedError {
    case failed

    var errorDescription: String? { "Bulk rollover failed" }
}

private actor BulkCarryoverRepository: BudgetRepositoryProtocol {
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

    private let loaded: LoadedBudgetMonth
    private let updated: LoadedBudgetMonth
    private let refreshPending: Bool
    var commandCount: Int { commands.count }
    private let mutationError: Error?
    private let suspendsMutation: Bool
    private var commands: [BulkCarryoverCommand] = []
    private var mutationContinuation: CheckedContinuation<Void, Never>?
    private var mutationStartedWaiters: [CheckedContinuation<Void, Never>] = []
    private var mutationStarted = false

    init(
        loaded: LoadedBudgetMonth,
        updated: LoadedBudgetMonth,
        refreshPending: Bool = false,
        mutationError: Error? = nil,
        suspendsMutation: Bool = false
    ) {
        self.loaded = loaded
        self.updated = updated
        self.refreshPending = refreshPending
        self.mutationError = mutationError
        self.suspendsMutation = suspendsMutation
    }

    func waitUntilMutationStarted() async {
        if mutationStarted { return }
        await withCheckedContinuation { mutationStartedWaiters.append($0) }
    }

    func resumeMutation() {
        mutationContinuation?.resume()
        mutationContinuation = nil
    }

    func onlyCommand() throws -> BulkCarryoverCommand {
        try #require(commands.first)
    }

    func readBudgetMonth(budgetID: String, month: String, allowingFallback: Bool) async throws -> LoadedBudgetMonth {
        refreshPending && mutationStarted ? updated : loaded
    }

    func currentBudgetMonth(
        budgetID: String,
        preferredMonth: String
    ) async throws -> LoadedBudgetMonth {
        refreshPending && mutationStarted ? updated : loaded
    }

    func budgetMonth(
        budgetID: String,
        selectedMonth: String
    ) async throws -> LoadedBudgetMonth {
        loaded
    }

    func setAllExpenseCategoryCarryoverAndRefresh(expectedMode: BudgetModeIdentity? = nil,
        carryover: Bool,
        budgetID: String,
        startMonth: String
    ) async throws -> LoadedBudgetMonth? {
        commands.append(BulkCarryoverCommand(
            carryover: carryover,
            expectedMode: expectedMode,
            budgetID: budgetID,
            startMonth: startMonth
        ))
        mutationStarted = true
        mutationStartedWaiters.forEach { $0.resume() }
        mutationStartedWaiters = []
        if suspendsMutation {
            await withCheckedContinuation { mutationContinuation = $0 }
        }
        if let mutationError { throw mutationError }
        return refreshPending ? nil : updated
    }

    func assignCategoryBudgetAndRefresh(expectedMode: BudgetModeIdentity? = nil,
        categoryID: String,
        budgeted: Int,
        budgetID: String,
        month: String,
        actionSource: BudgetActionSource,
        didAssign: @escaping @MainActor @Sendable () async -> Void
    ) async throws -> LoadedBudgetMonth? { loaded }

    func setCategoryCarryoverAndRefresh(expectedMode: BudgetModeIdentity? = nil,
        categoryID: String,
        carryover: Bool,
        budgetID: String,
        startMonth: String,
        didSetCarryover: @escaping @MainActor @Sendable () async -> Void
    ) async throws -> LoadedBudgetMonth? { loaded }

    func setCategoryHiddenAndRefresh(
        categoryID: String,
        hidden: Bool,
        budgetID: String,
        month: String,
        didUpdate: @escaping @MainActor @Sendable () async -> Void
    ) async throws -> LoadedBudgetMonth? { loaded }

    func setCategoryGroupHiddenAndRefresh(
        groupID: String,
        hidden: Bool,
        budgetID: String,
        month: String,
        didUpdate: @escaping @MainActor @Sendable () async -> Void
    ) async throws -> LoadedBudgetMonth? { loaded }

    func applyBudgetTemplateAndRefresh(expectedMode: BudgetModeIdentity? = nil,
        command: BudgetTemplateCommand,
        budgetID: String,
        month: String,
        didApply: @escaping @MainActor @Sendable () async -> Void
    ) async throws -> LoadedBudgetMonth? { loaded }

    func moveMoneyAndRefresh(expectedMode: BudgetModeIdentity? = nil,
        commands: [BudgetMoveMoneyCommand],
        budgetID: String,
        month: String,
        actionSource: BudgetActionSource,
        didMove: @escaping @MainActor @Sendable () async -> Void
    ) async throws -> LoadedBudgetMonth? { loaded }

}
