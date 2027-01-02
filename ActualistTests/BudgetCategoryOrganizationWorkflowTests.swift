import Testing
@testable import Actualist

@MainActor
struct BudgetCategoryOrganizationWorkflowTests {
    @Test func createAndRenameSubmitTrimmedCommands() async throws {
        let repository = CategoryLifecycleRecordingRepository()
        let workflow = BudgetCategoryOrganizationWorkflow()
        let expense = group("expense", "Expenses", false, [])
        let category = category("food", "Food", false, "expense")

        _ = await workflow.createCategory(
            name: "  Fuel  ", group: expense, isTrackingBudget: false,
            selectedMonth: "2026-07", budgetID: "budget", repository: repository
        )
        workflow.cancel()
        _ = await workflow.renameCategory(
            category, name: " Dining ", isTrackingBudget: false,
            selectedMonth: "2026-07", budgetID: "budget", repository: repository
        )

        #expect(await repository.createdCategories == [.init(name: "Fuel", groupID: "expense")])
        #expect(await repository.renamedCategories == [.init(id: "food", name: "Dining")])
    }

    @Test func emptyNamesAndEnvelopeIncomeNeverReachRepository() async {
        let repository = CategoryLifecycleRecordingRepository()
        let workflow = BudgetCategoryOrganizationWorkflow()
        let income = group("income", "Income", true, [])

        #expect(await workflow.createGroup(name: "  ", selectedMonth: "2026-07", budgetID: "budget", repository: repository) == nil)
        #expect(workflow.errorMessage == "Enter a name for the category group.")
        #expect(await workflow.createCategory(
            name: "Salary", group: income, isTrackingBudget: false,
            selectedMonth: "2026-07", budgetID: "budget", repository: repository
        ) == nil)
        #expect(workflow.errorMessage == "Income categories cannot be changed in this type of budget.")
        #expect(await repository.createdCategories.isEmpty)
    }

    @Test func cancelDuringAnInFlightCreateIsRefusedAndTheResultIsPublished() async throws {
        let repository = CategoryLifecycleRecordingRepository(suspendCreates: true)
        let workflow = BudgetCategoryOrganizationWorkflow()
        let first = Task {
            await workflow.createGroup(name: "Bills", selectedMonth: "2026-07", budgetID: "budget", repository: repository)
        }
        await repository.waitUntilCreateStarted()
        let second = await workflow.createGroup(name: "Other", selectedMonth: "2026-07", budgetID: "budget", repository: repository)
        #expect(second == nil)
        workflow.cancel()
        try #require(workflow.isSubmitting)
        let third = await workflow.createGroup(name: "Third", selectedMonth: "2026-07", budgetID: "budget", repository: repository)
        #expect(third == nil)
        await repository.finishCreate()
        #expect(await first.value != nil)
        #expect(workflow.isSubmitting)
        workflow.cancel()
        #expect(!workflow.isSubmitting)
        #expect(await repository.createdGroups == ["Bills"])
    }

    @Test func cancelDuringAnInFlightRenameIsRefusedAndTheResultIsPublished() async throws {
        let repository = CategoryLifecycleRecordingRepository(suspendWrites: true)
        let workflow = BudgetCategoryOrganizationWorkflow()
        let existing = category("food", "Food", false, "everyday")
        defer { repository.writeRelease.trip() }
        let first = Task {
            await workflow.renameCategory(
                existing, name: "Groceries", isTrackingBudget: false,
                selectedMonth: "2026-07", budgetID: "budget", repository: repository
            )
        }
        await repository.writeEntered.wait()
        workflow.cancel()
        try #require(workflow.isSubmitting)
        let second = await workflow.renameCategory(
            existing, name: "Other", isTrackingBudget: false,
            selectedMonth: "2026-07", budgetID: "budget", repository: repository
        )
        #expect(second == nil)
        repository.writeRelease.trip()
        #expect(await first.value != nil)
        #expect(workflow.isSubmitting)
        workflow.cancel()
        #expect(!workflow.isSubmitting)
        #expect(await repository.renamedCategories == [.init(id: "food", name: "Groceries")])
    }

    @Test func lifecycleControllerUsesHiddenGroupsAndTreatsUnchangedRenameAsSaved() async {
        let repository = CategoryLifecycleRecordingRepository()
        let controller = BudgetCategoryLifecycleController()
        let hidden = BudgetMonthCategoryGroup(
            id: "hidden", name: "Hidden Group", isIncome: false, hidden: true,
            budgeted: 0, spent: 0, balance: 0, categories: []
        )
        let create = BudgetCategoryLifecycleSheet.createCategory(
            groups: [hidden], isTrackingBudget: false
        )
        controller.prepare(create)
        let failing = CategoryLifecycleRecordingRepository(rejectCreates: true)
        #expect(await !controller.submitName(
            "Fuel", selectedGroupID: hidden.id, sheet: create, selectedMonth: "2026-07",
            budgetID: "budget", repository: failing
        ))
        #expect(!controller.isSubmitting)
        #expect(controller.errorMessage != nil)
        #expect(await controller.submitName(
            "Fuel",
            selectedGroupID: hidden.id,
            sheet: create,
            selectedMonth: "2026-07",
            budgetID: "budget",
            repository: repository
        ))
        #expect(await repository.createdCategories == [.init(name: "Fuel", groupID: "hidden")])
        #expect(controller.successFeedback == 1)
        #expect(controller.isSubmitting)
        #expect(await !controller.submitName(
            "Another", selectedGroupID: hidden.id, sheet: create, selectedMonth: "2026-07",
            budgetID: "budget", repository: repository
        ))
        #expect(await repository.createdCategories.count == 1)

        let pending = CategoryLifecycleRecordingRepository(refreshPending: true)
        let other = BudgetCategoryLifecycleController()
        other.prepare(create)
        #expect(await other.submitName(
            "Fuel", selectedGroupID: hidden.id, sheet: create, selectedMonth: "2026-07",
            budgetID: "budget", repository: pending
        ))
        #expect(other.isSubmitting)
        #expect(await !other.submitName(
            "Another", selectedGroupID: hidden.id, sheet: create, selectedMonth: "2026-07",
            budgetID: "budget", repository: pending
        ))
        #expect(await pending.createdCategories.count == 1)
        #expect(other.successFeedback == 1)
        #expect(other.organization.errorMessage == nil)

        let existing = category("food", "Food", false, "hidden")
        let rename = BudgetCategoryLifecycleSheet.renameCategory(existing, isTrackingBudget: false)
        controller.prepare(rename)
        #expect(await controller.submitName(
            " Food ",
            selectedGroupID: nil,
            sheet: rename,
            selectedMonth: "2026-07",
            budgetID: "budget",
            repository: repository
        ))
        #expect(await repository.renamedCategories.isEmpty)
        // An unchanged rename dismisses the sheet but is not a commit.
        #expect(controller.successFeedback == 1)
    }

    @Test func lifecycleControllerAllowsTrackingIncomeAndIncludesItInReorder() async {
        let repository = CategoryLifecycleRecordingRepository()
        let controller = BudgetCategoryLifecycleController()
        let income = group("income", "Income", true, [])
        let create = BudgetCategoryLifecycleSheet.createCategory(
            groups: [income], isTrackingBudget: true
        )
        controller.prepare(create)

        #expect(await controller.submitName(
            "Paycheck",
            selectedGroupID: income.id,
            sheet: create,
            selectedMonth: "2026-07",
            budgetID: "budget",
            repository: repository
        ))
        #expect(await repository.createdCategories == [.init(name: "Paycheck", groupID: "income")])

        controller.prepare(.reorder(groups: [income], isTrackingBudget: true))
        #expect(controller.reorder.draft?.groups.map(\.id) == ["income"])
    }
}

actor CategoryLifecycleRecordingRepository: BudgetCategoryLifecycleRepositoryProtocol {
    struct CreatedCategory: Equatable, Sendable { let name: String; let groupID: String }
    struct RenamedEntity: Equatable, Sendable { let id: String; let name: String }

    private(set) var createdCategories: [CreatedCategory] = []
    private(set) var createdGroups: [String] = []
    private(set) var renamedCategories: [RenamedEntity] = []
    private(set) var renamedGroups: [RenamedEntity] = []
    private(set) var outlines: [BudgetCategoryOutlineCommand] = []
    private(set) var transferChecks: [String] = []
    private(set) var deletedCategories: [(id: String, transferID: String?)] = []
    private(set) var deletedGroups: [(id: String, transferID: String?)] = []
    private let refreshPending: Bool
    private let rejectCreates: Bool
    private let suspendCreates: Bool
    private let suspendTransferChecks: Bool
    private let suspendDeletes: Bool
    private let suspendWrites: Bool
    nonisolated let writeEntered = TestLatch()
    nonisolated let writeRelease = TestLatch()
    private let transferRequiredIDs: Set<String>
    private let choices: CategoryChoices
    private var createStarted = false
    private var createStartedWaiters: [CheckedContinuation<Void, Never>] = []
    private var createContinuation: CheckedContinuation<Void, Never>?
    private var transferCheckStartedWaiters: [CheckedContinuation<Void, Never>] = []
    private var transferCheckContinuation: CheckedContinuation<Void, Never>?
    private var deleteStartedWaiters: [CheckedContinuation<Void, Never>] = []
    private var deleteContinuation: CheckedContinuation<Void, Never>?

    init(
        refreshPending: Bool = false,
        rejectCreates: Bool = false,
        suspendCreates: Bool = false,
        suspendTransferChecks: Bool = false,
        suspendDeletes: Bool = false,
        suspendWrites: Bool = false,
        transferRequiredIDs: Set<String> = [],
        choices: CategoryChoices = CategoryChoices(groups: [], categories: [])
    ) {
        self.refreshPending = refreshPending
        self.rejectCreates = rejectCreates
        self.suspendCreates = suspendCreates
        self.suspendTransferChecks = suspendTransferChecks
        self.suspendDeletes = suspendDeletes
        self.suspendWrites = suspendWrites
        self.transferRequiredIDs = transferRequiredIDs
        self.choices = choices
    }

    func waitUntilCreateStarted() async {
        if createStarted { return }
        await withCheckedContinuation { createStartedWaiters.append($0) }
    }

    func finishCreate() {
        createContinuation?.resume()
        createContinuation = nil
    }

    func waitUntilTransferCheckStarted() async {
        if !transferChecks.isEmpty { return }
        await withCheckedContinuation { transferCheckStartedWaiters.append($0) }
    }

    func finishTransferCheck() {
        transferCheckContinuation?.resume()
        transferCheckContinuation = nil
    }

    func waitUntilDeleteStarted() async {
        if !deletedCategories.isEmpty || !deletedGroups.isEmpty { return }
        await withCheckedContinuation { deleteStartedWaiters.append($0) }
    }

    func finishDelete() {
        deleteContinuation?.resume()
        deleteContinuation = nil
    }

    func categoryChoices(budgetID: String) async throws -> CategoryChoices { choices }

    func createCategoryAndRefresh(name: String, groupID: String, budgetID: String, month: String) async throws -> LoadedBudgetMonth? {
        if rejectCreates { throw LocalFirstError.refusedChange("Duplicate category") }
        createdCategories.append(.init(name: name, groupID: groupID))
        return refreshPending ? nil : emptyCategoryLifecycleMonth
    }

    func createCategoryGroupAndRefresh(name: String, budgetID: String, month: String) async throws -> LoadedBudgetMonth? {
        createdGroups.append(name)
        if suspendCreates {
            createStarted = true
            createStartedWaiters.forEach { $0.resume() }
            createStartedWaiters = []
            await withCheckedContinuation { createContinuation = $0 }
        }
        return refreshPending ? nil : emptyCategoryLifecycleMonth
    }

    func renameCategoryAndRefresh(categoryID: String, name: String, budgetID: String, month: String) async throws -> LoadedBudgetMonth? {
        renamedCategories.append(.init(id: categoryID, name: name))
        if suspendWrites {
            writeEntered.trip()
            await writeRelease.wait()
        }
        return refreshPending ? nil : emptyCategoryLifecycleMonth
    }

    func renameCategoryGroupAndRefresh(groupID: String, name: String, budgetID: String, month: String) async throws -> LoadedBudgetMonth? {
        renamedGroups.append(.init(id: groupID, name: name))
        return refreshPending ? nil : emptyCategoryLifecycleMonth
    }

    func applyCategoryOutlineAndRefresh(draft: BudgetCategoryOutlineCommand, budgetID: String, month: String) async throws -> LoadedBudgetMonth? {
        outlines.append(draft)
        if suspendWrites {
            writeEntered.trip()
            await writeRelease.wait()
        }
        return refreshPending ? nil : emptyCategoryLifecycleMonth
    }

    func categoryNeedsTransfer(categoryID: String, budgetID: String) async throws -> Bool {
        transferChecks.append(categoryID)
        transferCheckStartedWaiters.forEach { $0.resume() }
        transferCheckStartedWaiters = []
        if suspendTransferChecks {
            await withCheckedContinuation { transferCheckContinuation = $0 }
        }
        return transferRequiredIDs.contains(categoryID)
    }

    func deleteCategoryAndRefresh(categoryID: String, transferCategoryID: String?, budgetID: String, month: String) async throws -> LoadedBudgetMonth? {
        deletedCategories.append((categoryID, transferCategoryID))
        deleteStartedWaiters.forEach { $0.resume() }
        deleteStartedWaiters = []
        if suspendDeletes { await withCheckedContinuation { deleteContinuation = $0 } }
        return refreshPending ? nil : emptyCategoryLifecycleMonth
    }

    func deleteCategoryGroupAndRefresh(groupID: String, transferCategoryID: String?, budgetID: String, month: String) async throws -> LoadedBudgetMonth? {
        deletedGroups.append((groupID, transferCategoryID))
        deleteStartedWaiters.forEach { $0.resume() }
        deleteStartedWaiters = []
        if suspendDeletes { await withCheckedContinuation { deleteContinuation = $0 } }
        return refreshPending ? nil : emptyCategoryLifecycleMonth
    }
}

let emptyCategoryLifecycleMonth = LoadedBudgetMonth(
    availableMonths: ["2026-07"], selectedMonth: "2026-07",
    month: BudgetMonth(
        month: "2026-07", incomeAvailable: 0, lastMonthOverspent: 0, forNextMonth: 0,
        totalBudgeted: 0, toBudget: 0, fromLastMonth: 0, totalIncome: 0,
        totalSpent: 0, totalBalance: 0, categoryGroups: []
    ),
    alerts: []
)

private func group(
    _ id: String,
    _ name: String,
    _ isIncome: Bool,
    _ categories: [BudgetMonthCategory]
) -> BudgetMonthCategoryGroup {
    BudgetMonthCategoryGroup(
        id: id, name: name, isIncome: isIncome, hidden: false,
        budgeted: 0, spent: 0, balance: 0, categories: categories
    )
}

private func category(
    _ id: String,
    _ name: String,
    _ isIncome: Bool,
    _ groupID: String
) -> BudgetMonthCategory {
    BudgetMonthCategory(
        id: id, name: name, isIncome: isIncome, hidden: false, groupID: groupID,
        budgeted: 0, spent: 0, balance: 0, carryover: false
    )
}
