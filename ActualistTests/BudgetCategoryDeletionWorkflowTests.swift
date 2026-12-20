import Testing
@testable import Actualist

@MainActor
struct BudgetCategoryDeletionWorkflowTests {
    @Test func categoryPreparationIncludesHiddenSameKindDestinationsAndExcludesVictim() async {
        let victim = category("victim", "Victim", false, "expense", hidden: false)
        let hidden = category("hidden", "Hidden", false, "expense", hidden: true)
        let income = category("income", "Income", true, "income", hidden: false)
        let groups = [
            group("expense", "Expenses", false, false, [victim, hidden]),
            group("income", "Income", true, false, [income])
        ]
        let repository = CategoryLifecycleRecordingRepository(transferRequiredIDs: ["victim"])
        let workflow = BudgetCategoryDeletionWorkflow()

        await workflow.prepareCategory(
            victim, groups: groups, isTrackingBudget: false,
            budgetID: "budget", opening: BudgetActionOpening { 1 }, repository: repository
        )

        #expect(workflow.state == .ready(requiresTransfer: true))
        #expect(workflow.destinations.map(\.id) == ["hidden"])
        #expect(workflow.destinations.first?.hidden == true)
        workflow.selectDestination("income")
        #expect(workflow.selectedDestinationID == nil)
        workflow.selectDestination("hidden")
        #expect(workflow.selectedDestinationID == "hidden")
    }

    @Test func groupPreparationChecksUntilTransferIsRequiredAndSubmitsOneDestination() async {
        let one = category("one", "One", false, "victim", hidden: false)
        let two = category("two", "Two", false, "victim", hidden: false)
        let destination = category("destination", "Destination", false, "other", hidden: false)
        let victim = group("victim", "Victim", false, false, [one, two])
        let groups = [victim, group("other", "Other", false, false, [destination])]
        let repository = CategoryLifecycleRecordingRepository(transferRequiredIDs: ["two"])
        let workflow = BudgetCategoryDeletionWorkflow()

        await workflow.prepareGroup(
            victim, groups: groups, isTrackingBudget: false,
            budgetID: "budget", opening: BudgetActionOpening { 1 }, repository: repository
        )
        #expect(await repository.transferChecks == ["one", "two"])
        #expect(workflow.state == .ready(requiresTransfer: true))
        #expect(workflow.destinations.map(\.id) == ["destination"])
        #expect(await workflow.delete(
            selectedMonth: "2026-07", budgetID: "budget", repository: repository
        ) == nil)
        #expect(workflow.errorMessage != nil)

        workflow.selectDestination("destination")
        #expect(await workflow.delete(
            selectedMonth: "2026-07", budgetID: "budget", repository: repository
        ) != nil)
        #expect(await repository.deletedGroups.map(\.id) == ["victim"])
        #expect(await repository.deletedGroups.map(\.transferID) == ["destination"])
        #expect(workflow.state == .idle)
    }

    @Test func lifecycleControllerDeletesImmediatelyWhenTransferIsNotRequired() async {
        let victim = category("victim", "Victim", false, "expense", hidden: false)
        let destination = category("destination", "Destination", false, "expense", hidden: false)
        let groups = [group("expense", "Expenses", false, false, [victim, destination])]
        let repository = CategoryLifecycleRecordingRepository()
        let controller = BudgetCategoryLifecycleController()

        let result = await controller.requestDeleteCategory(
            victim,
            groups: groups,
            isTrackingBudget: false,
            selectedMonth: "2026-07",
            budgetID: "budget",
            opening: BudgetActionOpening { 1 },
            repository: repository
        )

        #expect(result == .deleted)
        #expect(await repository.deletedCategories.map(\.id) == ["victim"])
        #expect(await repository.deletedCategories.first?.transferID == nil)
        #expect(controller.deletion.state == .idle)

        let pending = CategoryLifecycleRecordingRepository(refreshPending: true)
        let committed = await controller.requestDeleteCategory(
            victim, groups: groups, isTrackingBudget: false, selectedMonth: "2026-07",
            budgetID: "budget", opening: BudgetActionOpening { 1 }, repository: pending
        )
        #expect(committed == .deleted)
        #expect(await pending.deletedCategories.count == 1)
        #expect(controller.deletion.errorMessage == nil)
        #expect(controller.deletion.state == .idle)

        let emptyGroup = group("empty", "Empty", false, false, [])
        let groupResult = await controller.requestDeleteGroup(
            emptyGroup,
            groups: [emptyGroup, groups[0]],
            isTrackingBudget: false,
            selectedMonth: "2026-07",
            budgetID: "budget",
            opening: BudgetActionOpening { 1 },
            repository: repository
        )
        #expect(groupResult == .deleted)
        #expect(await repository.deletedGroups.map(\.id) == ["empty"])
        #expect(await repository.deletedGroups.first?.transferID == nil)
    }

    @Test func lifecycleControllerRequiresReviewAndDestinationBeforeDeleting() async throws {
        let victim = category("victim", "Victim", false, "expense", hidden: false)
        let destination = category("destination", "Destination", false, "expense", hidden: true)
        let groups = [group("expense", "Expenses", false, false, [victim, destination])]
        let repository = CategoryLifecycleRecordingRepository(transferRequiredIDs: ["victim"])
        let controller = BudgetCategoryLifecycleController()

        let result = await controller.requestDeleteCategory(
            victim,
            groups: groups,
            isTrackingBudget: false,
            selectedMonth: "2026-07",
            budgetID: "budget",
            opening: BudgetActionOpening { 1 },
            repository: repository
        )

        #expect(result == .review(.deleteCategory(victim)))
        #expect(await repository.deletedCategories.isEmpty)
        #expect(await !controller.confirmDeletion(
            selectedMonth: "2026-07", budgetID: "budget", repository: repository
        ))
        controller.deletion.selectDestination("destination")
        #expect(await controller.confirmDeletion(
            selectedMonth: "2026-07", budgetID: "budget", repository: repository
        ))
        #expect(await repository.deletedCategories.first?.transferID == "destination")

        let budgets = SwitchableBudgets("budget")
        let victimGroup = groups[0]
        let other = group("other-group", "Other", false, false, [
            category("other", "Other", false, "other-group", hidden: false)
        ])
        let review = await controller.requestDeleteGroup(
            victimGroup, groups: [victimGroup, other], isTrackingBudget: false, selectedMonth: "2026-07",
            budgetID: "budget", opening: budgets.scope.opening, repository: repository
        )
        #expect(review == .review(.deleteGroup(victimGroup)))
        controller.deletion.selectDestination("other")
        try #require(controller.deletion.selectedDestinationID == "other")
        budgets.generation += 1
        #expect(await !controller.confirmDeletion(
            selectedMonth: "2026-07", budgetID: "budget", repository: repository
        ))
        #expect(await repository.deletedGroups.isEmpty)
    }

    @Test func reviewCopyUsesActualIncomeWording() {
        let target = BudgetCategoryDeletionWorkflow.Target.category(
            id: "income", name: "Paycheck", isIncome: true
        )

        #expect(target.reviewMessage.contains("has transactions or a leftover balance"))
        #expect(target.reviewMessage.contains("Choose another category to take over"))
    }

    @Test func envelopeIncomeIntentNeverReachesRepository() async {
        let income = category("income", "Income", true, "income", hidden: false)
        let groups = [group("income", "Income", true, false, [income])]
        let repository = CategoryLifecycleRecordingRepository(transferRequiredIDs: ["income"])
        let workflow = BudgetCategoryDeletionWorkflow()

        await workflow.prepareCategory(
            income, groups: groups, isTrackingBudget: false,
            budgetID: "budget", opening: BudgetActionOpening { 1 }, repository: repository
        )

        #expect(workflow.state == .idle)
        #expect(workflow.errorMessage == "Income categories cannot be changed in this type of budget.")
        #expect(await repository.transferChecks.isEmpty)
    }

    @Test func cancellationDropsStalePreparationAndSubmissionAndIgnoresConcurrentSubmit() async {
        let victim = category("victim", "Victim", false, "expense", hidden: false)
        let destination = category("destination", "Destination", false, "expense", hidden: false)
        let groups = [group("expense", "Expenses", false, false, [victim, destination])]

        let checkingRepository = CategoryLifecycleRecordingRepository(
            suspendTransferChecks: true, transferRequiredIDs: ["victim"]
        )
        let checkingWorkflow = BudgetCategoryDeletionWorkflow()
        let prepare = Task {
            await checkingWorkflow.prepareCategory(
                victim, groups: groups, isTrackingBudget: false,
                budgetID: "budget", opening: BudgetActionOpening { 1 }, repository: checkingRepository
            )
        }
        await checkingRepository.waitUntilTransferCheckStarted()
        checkingWorkflow.cancel()
        await checkingRepository.finishTransferCheck()
        await prepare.value
        #expect(checkingWorkflow.state == .idle)
        #expect(checkingWorkflow.target == nil)

        let deletingRepository = CategoryLifecycleRecordingRepository(
            suspendDeletes: true, transferRequiredIDs: ["victim"]
        )
        let deletingWorkflow = BudgetCategoryDeletionWorkflow()
        await deletingWorkflow.prepareCategory(
            victim, groups: groups, isTrackingBudget: false,
            budgetID: "budget", opening: BudgetActionOpening { 1 }, repository: deletingRepository
        )
        deletingWorkflow.selectDestination("destination")
        let first = Task {
            await deletingWorkflow.delete(
                selectedMonth: "2026-07", budgetID: "budget", repository: deletingRepository
            )
        }
        await deletingRepository.waitUntilDeleteStarted()
        let second = await deletingWorkflow.delete(
            selectedMonth: "2026-07", budgetID: "budget", repository: deletingRepository
        )
        #expect(second == nil)
        deletingWorkflow.cancel()
        await deletingRepository.finishDelete()
        #expect(await first.value == nil)
        #expect(deletingWorkflow.state == .idle)
        #expect(await deletingRepository.deletedCategories.count == 1)
    }

    // MARK: startDelete (shared by the compact and wide Budget layouts)

    @Test func startDeleteDeletesAnUnusedCategoryFromTheStartingMonthAndBudget() async {
        let victim = category("victim", "Victim", false, "expense", hidden: false)
        let groups = [group("expense", "Expenses", false, false, [victim])]
        let repository = CategoryLifecycleRecordingRepository()
        let controller = BudgetCategoryLifecycleController()
        var reviews = 0
        var deleted = 0
        await controller.startDeleteCategory(
            victim, groups: groups, isTrackingBudget: false, month: "2026-07",
            budget: SwitchableBudgets("budget").scope, repository: repository,
            onReview: { _ in reviews += 1 }, onDeleted: { deleted += 1 }
        )
        #expect(await repository.deletedCategories.map(\.id) == ["victim"])
        #expect(reviews == 0)
        #expect(deleted == 1)

        let budgets = SwitchableBudgets("budget")
        let delayed = CategoryLifecycleRecordingRepository(suspendTransferChecks: true)
        let task = Task {
            await controller.startDeleteCategory(
                victim, groups: groups, isTrackingBudget: false, month: "2026-07",
                budget: budgets.scope, repository: delayed,
                onReview: { _ in reviews += 1 }, onDeleted: { deleted += 1 }
            )
        }
        await delayed.waitUntilTransferCheckStarted()
        budgets.generation += 1
        await delayed.finishTransferCheck()
        await task.value
        #expect(await delayed.deletedCategories.isEmpty)
        #expect(reviews == 0)
        #expect(deleted == 1)
    }

    @Test func startDeleteHandsATransferReviewToTheLayoutWithoutDeleting() async {
        let victim = category("victim", "Victim", false, "expense", hidden: false)
        let groups = [group("expense", "Expenses", false, false, [victim])]
        let repository = CategoryLifecycleRecordingRepository(transferRequiredIDs: ["victim"])
        let controller = BudgetCategoryLifecycleController()
        var reviewed: [BudgetCategoryLifecycleSheet] = []
        var deleted = 0
        await controller.startDeleteCategory(
            victim, groups: groups, isTrackingBudget: false, month: "2026-07",
            budget: SwitchableBudgets("budget").scope, repository: repository,
            onReview: { reviewed.append($0) }, onDeleted: { deleted += 1 }
        )
        #expect(reviewed == [.deleteCategory(victim)])
        #expect(deleted == 0)
        #expect(await repository.deletedCategories.isEmpty)
    }

    @Test func startDeleteDoesNothingWhileTheVisibleBudgetIsNotTheSelectedOne() async {
        let victim = category("victim", "Victim", false, "expense", hidden: false)
        let groups = [group("expense", "Expenses", false, false, [victim])]
        let repository = CategoryLifecycleRecordingRepository()
        let controller = BudgetCategoryLifecycleController()
        var callbacks = 0
        await controller.startDeleteCategory(
            victim, groups: groups, isTrackingBudget: false, month: "2026-07",
            budget: SwitchableBudgets(visible: "budget", selected: "other").scope, repository: repository,
            onReview: { _ in callbacks += 1 }, onDeleted: { callbacks += 1 }
        )
        #expect(await repository.deletedCategories.isEmpty)
        #expect(callbacks == 0)
    }

    @Test func startDeleteDoesNotRefreshWhenTheBudgetChangesDuringTheDelete() async {
        let victim = category("victim", "Victim", false, "expense", hidden: false)
        let groups = [group("expense", "Expenses", false, false, [victim])]
        let repository = CategoryLifecycleRecordingRepository(suspendDeletes: true)
        let controller = BudgetCategoryLifecycleController()
        let budgets = SwitchableBudgets("budget")
        var deleted = 0
        let task = Task { @MainActor in
            await controller.startDeleteCategory(
                victim, groups: groups, isTrackingBudget: false, month: "2026-07",
                budget: budgets.scope, repository: repository,
                onReview: { _ in }, onDeleted: { deleted += 1 }
            )
        }
        await repository.waitUntilDeleteStarted()
        budgets.selected = "other"
        await repository.finishDelete()
        await task.value
        #expect(await repository.deletedCategories.map(\.id) == ["victim"])
        #expect(deleted == 0)
    }

    @Test func startDeleteGroupDeletesAnEmptyGroupAndReportsIt() async {
        let empty = group("empty", "Empty", false, false, [])
        let repository = CategoryLifecycleRecordingRepository()
        let controller = BudgetCategoryLifecycleController()
        var deleted = 0
        await controller.startDeleteGroup(
            empty, groups: [empty], isTrackingBudget: false, month: "2026-07",
            budget: SwitchableBudgets("budget").scope, repository: repository,
            onReview: { _ in }, onDeleted: { deleted += 1 }
        )
        #expect(await repository.deletedGroups.map(\.id) == ["empty"])
        #expect(deleted == 1)
    }
}

private func group(
    _ id: String,
    _ name: String,
    _ isIncome: Bool,
    _ hidden: Bool,
    _ categories: [BudgetMonthCategory]
) -> BudgetMonthCategoryGroup {
    BudgetMonthCategoryGroup(
        id: id, name: name, isIncome: isIncome, hidden: hidden,
        budgeted: 0, spent: 0, balance: 0, categories: categories
    )
}

private func category(
    _ id: String,
    _ name: String,
    _ isIncome: Bool,
    _ groupID: String,
    hidden: Bool
) -> BudgetMonthCategory {
    BudgetMonthCategory(
        id: id, name: name, isIncome: isIncome, hidden: hidden, groupID: groupID,
        budgeted: 0, spent: 0, balance: 0, carryover: false
    )
}
