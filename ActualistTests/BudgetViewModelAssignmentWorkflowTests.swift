import Foundation
import Testing
@testable import Actualist

@MainActor
struct BudgetViewModelAssignmentWorkflowTests {
    @Test func shownHiddenCategoriesKeepAssignmentDetails() throws {
        let model = BudgetViewModel(initialBudgetID: "budget")
        model.selectedMonth = "2026-06"
        model.budgetMonth = BudgetViewModelFixtures.hiddenActionBudgetMonth()

        let categories = model.budgetMonth?.categoryGroups.flatMap(\.categories) ?? []
        #expect(categories.count == 2)
        for category in categories {
            model.beginAssignmentEditing(for: category)

            let details = try #require(model.activeCategoryMonthDetails)
            #expect(details.category.id == category.id)
            #expect(details.month == "2026-06")
        }
    }

    @Test func exposesActiveCategoryMonthDetailsForTheAssignmentSheet() throws {
        let model = BudgetViewModel(initialBudgetID: "budget")
        model.selectedMonth = "2026-06"
        model.budgetMonth = try BudgetViewModelFixtures.decodeBudgetMonth(
            visibleCategoryBalance: 37_655,
            hiddenCategoryBalance: 0,
            categoryBudgeted: 50_000,
            categorySpent: -12_345,
            lastMonthOverspent: 0
        )
        let category = try #require(model.visibleGroups.first?.visibleCategories.first)

        model.beginAssignmentEditing(for: category)

        let details = try #require(model.activeCategoryMonthDetails)
        #expect(details.category.id == "mortgage")
        #expect(details.month == "2026-06")
        #expect(details.budgetedAmount == 50_000)
        #expect(details.spentAmount == 12_345)
        #expect(details.remainingAmount == 37_655)
    }

    @Test func categoryDetailsOptimisticallySetsCarryoverAndAppliesReloadedCategory() async throws {
        let initialMonth = try BudgetViewModelFixtures.decodeBudgetMonth(
            visibleCategoryBalance: -2_500,
            hiddenCategoryBalance: 0,
            visibleCategoryCarryover: false,
            lastMonthOverspent: 0
        )
        let updatedMonth = try BudgetViewModelFixtures.decodeBudgetMonth(
            visibleCategoryBalance: -2_500,
            hiddenCategoryBalance: 0,
            visibleCategoryCarryover: true,
            lastMonthOverspent: 0
        )
        let initialCategory = try #require(
            initialMonth.categoryGroups.flatMap(\.categories).first { $0.id == "mortgage" }
        )
        let model = CategoryMonthDetailsViewModel(
            details: CategoryMonthDetails(
                category: initialCategory,
                month: "2026-06",
                modeIdentity: BudgetModeIdentity(storageID: "store", table: .tracking, revision: "rev-1")
            )
        )
        let repository = RecordingBudgetRepository(
            loadedMonth: LoadedBudgetMonth(
                modeIdentity: BudgetModeIdentity(storageID: "store", table: .tracking, revision: "rev-1"),
                availableMonths: ["2026-06"],
                selectedMonth: "2026-06",
                month: updatedMonth,
                alerts: []
            )
        )

        await model.setCarryover(true, budgetID: "budget", repository: repository)

        #expect(model.isCarryoverEnabled)
        #expect(model.details.category.carryover)
        #expect(!model.isUpdatingCarryover)
        #expect(model.carryoverErrorMessage == nil)

        let update = try await repository.onlyCarryoverUpdate()
        #expect(update.categoryID == "mortgage")
        #expect(update.carryover)
        #expect(update.budgetID == "budget")
        #expect(update.startMonth == "2026-06")
        #expect(update.expectedMode == BudgetModeIdentity(storageID: "store", table: .tracking, revision: "rev-1"))

        let pending = RecordingBudgetRepository(refreshPending: true)
        var followed = false
        await model.setCarryover(false, budgetID: "budget", repository: pending, currentRevision: { 1 }) {
            followed = true
            #expect(!model.isCarryoverEnabled)
        }
        #expect(followed)
        #expect(!model.isCarryoverEnabled)
        #expect(model.carryoverErrorMessage == nil)
        #expect(await pending.carryoverUpdateCount() == 1)
    }

    @Test func categoryDetailsRestoresCarryoverWhenTheWriteFails() async throws {
        let month = try BudgetViewModelFixtures.decodeBudgetMonth(
            visibleCategoryBalance: -2_500,
            hiddenCategoryBalance: 0,
            visibleCategoryCarryover: false,
            lastMonthOverspent: 0
        )
        let category = try #require(
            month.categoryGroups.flatMap(\.categories).first { $0.id == "mortgage" }
        )
        let model = CategoryMonthDetailsViewModel(
            details: CategoryMonthDetails(category: category, month: "2026-06")
        )
        var revisions = BudgetChangeRevisions()
        let repository = RecordingBudgetRepository(
            carryoverError: TestError("rollover failed"),
            duringCarryover: {
                #expect(model.isUpdatingCarryover)
                var deletion = BudgetDataChange.none
                deletion.insert(table: "categories")
                revisions.publish(deletion, budgetID: "budget")
            }
        )

        await model.setCarryover(true, budgetID: "budget", repository: repository) {
            revisions.revision(of: CategoryMonthDetailsViewModel.followedCaches, budgetID: "budget")
        } refreshDetails: {
            #expect(!model.isUpdatingCarryover)
            await model.refresh(budgetID: "budget", repository: repository)
        }

        #expect(!model.details.isAvailable)
        #expect(!model.isCarryoverEnabled)
        #expect(!model.isUpdatingCarryover)
        #expect(model.carryoverErrorMessage == "rollover failed")
    }

    @Test func trackingIncomeCarryoverIsBlockedForBothDirections() async throws {
        let repository = RecordingBudgetRepository()
        let mode = BudgetModeIdentity(storageID: "store", table: .tracking, revision: "rev-1")
        let income = BudgetMonthCategory(
            id: "income",
            name: "Income",
            isIncome: true,
            hidden: false,
            groupID: "income",
            budgeted: 0,
            spent: 0,
            balance: 0,
            carryover: false
        )
        let model = CategoryMonthDetailsViewModel(
            details: CategoryMonthDetails(category: income, month: "2026-06", modeIdentity: mode)
        )

        await model.setCarryover(true, budgetID: "budget", repository: repository)
        #expect(model.carryoverErrorMessage == "Rollover is not available for income in tracking budgets.")
        #expect(!model.isCarryoverEnabled)

        model.isCarryoverEnabled = true
        model.carryoverErrorMessage = nil
        await model.setCarryover(false, budgetID: "budget", repository: repository)
        #expect(model.carryoverErrorMessage == "Rollover is not available for income in tracking budgets.")
        #expect(model.isCarryoverEnabled)
    }

    @Test func lateCarryoverResultCannotOverwriteReloadedDetails() async throws {
        let mode = BudgetModeIdentity(storageID: "store", table: .tracking, revision: "rev-1")
        let convertedMode = BudgetModeIdentity(storageID: "store", table: .envelope, revision: "rev-2")
        let initialCategory = BudgetMonthCategory(
            id: "mortgage", name: "Mortgage", isIncome: false, hidden: false,
            groupID: "bills", budgeted: 0, spent: 0, balance: 0, carryover: false
        )
        let reloadedCategory = BudgetMonthCategory(
            id: "mortgage", name: "Mortgage", isIncome: false, hidden: false,
            groupID: "bills", budgeted: 700, spent: -100, balance: 600, carryover: false
        )
        let model = CategoryMonthDetailsViewModel(
            details: CategoryMonthDetails(category: initialCategory, month: "2026-06", modeIdentity: mode)
        )
        let repository = RecordingBudgetRepository(
            loadedMonth: LoadedBudgetMonth(
                modeIdentity: mode,
                availableMonths: ["2026-06"], selectedMonth: "2026-06",
                month: BudgetMonth(
                    month: "2026-06", incomeAvailable: 0, lastMonthOverspent: 0,
                    forNextMonth: 0, totalBudgeted: 0, toBudget: 0,
                    fromLastMonth: 0, totalIncome: 0, totalSpent: 0, totalBalance: 0,
                    categoryGroups: []
                ), alerts: []
            ),
            suspendsCarryover: true
        )

        let feed = AccountTransactionsViewModel(scope: .category(model.details), categoryModel: model)
        let transactions = AccountTransactionsRecordingRepository()
        func summary() -> AccountTransactionCategorySummaryPresentation? {
            feed.displayState(
                budgetID: "budget", repository: transactions, pendingNewTransactionIDs: [], privacyModeEnabled: false
            ).categorySummary
        }
        #expect(summary() != nil)
        let task = Task {
            await model.setCarryover(true, budgetID: "budget", repository: repository)
        }
        await repository.waitUntilCarryoverStarted()
        model.details = CategoryMonthDetails(category: reloadedCategory, month: "2026-06", modeIdentity: convertedMode)
        model.isCarryoverEnabled = false
        await repository.resumeCarryover()
        await task.value

        #expect(model.details.modeIdentity == convertedMode)
        #expect(feed.scope.categoryDetails?.modeIdentity == convertedMode)
        #expect(summary()?.remainingText == BudgetCurrency.usd.formatted(600))
        #expect(!model.isCarryoverEnabled)
        #expect(!model.isUpdatingCarryover)
        #expect(model.carryoverErrorMessage == nil)

        await model.refresh(budgetID: "budget", repository: repository)
        #expect(!feed.scope.showsSummaryHeader)
        #expect(summary() == nil)
    }

    @Test func directAssignmentInputReplacesOriginalAmount() throws {
        let model = BudgetViewModel(initialBudgetID: "budget")

        model.beginAssignmentEditing(for: try BudgetViewModelFixtures.decodeCategory(budgeted: 5_283))
        model.appendAssignmentDigit(5)
        model.appendAssignmentDigit(0)
        model.appendAssignmentDigit(0)

        #expect(model.assignmentWorkflow.draft?.finalBudgeted == 500)
        #expect(model.assignedAmountDisplay(for: try BudgetViewModelFixtures.decodeCategory(budgeted: 5_283)).primaryText.contains("5.00"))
    }

    @Test func directZeroAssignmentClearsOriginalAmount() throws {
        let model = BudgetViewModel(initialBudgetID: "budget")
        let category = try BudgetViewModelFixtures.decodeCategory(budgeted: 5_283)

        model.beginAssignmentEditing(for: category)
        model.appendAssignmentDigit(0)

        #expect(model.assignmentWorkflow.draft?.inputDigits == "0")
        #expect(model.assignmentWorkflow.draft?.finalBudgeted == 0)
        #expect(model.canSubmitAssignment)
        #expect(model.assignedAmountDisplay(for: category).primaryText.contains("0.00"))
    }

    @Test func plusAndMinusAssignmentInputApplyDeltasToOriginalAmount() throws {
        let model = BudgetViewModel(initialBudgetID: "budget")
        let category = try BudgetViewModelFixtures.decodeCategory(budgeted: 5_283)

        model.beginAssignmentEditing(for: category)
        model.setAssignmentInputMode(.subtraction)
        #expect(model.assignmentWorkflow.draft?.inputMode == .subtraction)
        #expect(model.assignedAmountDisplay(for: category).secondaryText?.hasPrefix("-") == true)

        model.setAssignmentInputMode(.addition)
        model.appendAssignmentDigit(5)
        model.appendAssignmentDigit(0)
        model.appendAssignmentDigit(0)

        #expect(model.assignmentWorkflow.draft?.finalBudgeted == 5_783)
        #expect(model.assignmentWorkflow.draft?.signedDelta == 500)
        #expect(model.assignedAmountDisplay(for: category).secondaryText?.contains("5.00") == true)

        model.setAssignmentInputMode(.subtraction)

        #expect(model.assignedAmountDisplay(for: category).secondaryText?.hasPrefix("-") == true)
        #expect(model.assignmentWorkflow.draft?.finalBudgeted == 4_783)
        #expect(model.assignmentWorkflow.draft?.signedDelta == -500)
        #expect(model.assignedAmountDisplay(for: category).secondaryText?.contains("-") == true)
    }

    @Test func assignmentInputIsCappedToMaxDigits() throws {
        let model = BudgetViewModel(initialBudgetID: "budget")
        model.beginAssignmentEditing(for: try BudgetViewModelFixtures.decodeCategory(budgeted: 0))

        for _ in 0..<(BudgetViewModel.maxAssignmentDigits + 5) {
            model.appendAssignmentDigit(9)
        }

        let digits = try #require(model.assignmentWorkflow.draft?.inputDigits)
        #expect(digits.count == BudgetViewModel.maxAssignmentDigits)
        #expect(Int(digits) != nil)
    }

    @Test func assignmentAndAllocationOverflowAreDetected() {
        let assignment = BudgetAssignmentDraft(
            categoryID: "category",
            originalBudgeted: Int.max,
            inputDigits: "1",
            inputMode: .addition
        )
        let allocation = BudgetMoveMoneyDraft(
            focusedCategoryID: "focused",
            focusedCategoryName: "Focused",
            focusedAvailable: 0,
            allocations: [
                BudgetMoveMoneyAllocation(
                    id: "one",
                    destination: .toBudget,
                    amount: Int.max
                ),
                BudgetMoveMoneyAllocation(
                    id: "two",
                    destination: .toBudget,
                    amount: 1
                )
            ]
        )

        #expect(assignment.validatedFinalBudgeted == nil)
        #expect(allocation.validatedTotalAllocatedAmount == nil)
    }

    @Test func assignmentInputSupportsBackspaceClearCancelAndNegativeFinalAmounts() throws {
        let model = BudgetViewModel(initialBudgetID: "budget")
        let category = try BudgetViewModelFixtures.decodeCategory(budgeted: 200)

        model.beginAssignmentEditing(for: category)
        model.setAssignmentInputMode(.subtraction)
        model.appendAssignmentDigit(5)
        model.appendAssignmentDigit(0)
        model.appendAssignmentDigit(0)
        model.deleteAssignmentDigit()

        #expect(model.assignmentWorkflow.draft?.inputDigits == "50")
        #expect(model.assignmentWorkflow.draft?.finalBudgeted == 150)

        model.appendAssignmentDigit(0)
        model.appendAssignmentDigit(0)

        #expect(model.assignmentWorkflow.draft?.finalBudgeted == -4_800)

        model.clearOrCancelAssignmentInput()
        #expect(model.assignmentWorkflow.draft?.inputDigits == "")

        model.clearOrCancelAssignmentInput()
        #expect(model.assignmentWorkflow.draft == nil)
    }

    @Test func successfulAssignmentSubmitsFinalAmountAndPreservesExpandedGroupsAfterRefetch() async throws {
        let model = BudgetViewModel(initialBudgetID: "budget")
        let category = try BudgetViewModelFixtures.decodeCategory(budgeted: 5_283)
        let repository = RecordingBudgetRepository(
            loadedMonth: LoadedBudgetMonth(
                availableMonths: ["2026-06"],
                selectedMonth: "2026-06",
                month: try BudgetViewModelFixtures.decodeBudgetMonth(
                    visibleCategoryBalance: 1_000,
                    hiddenCategoryBalance: 0,
                    categoryBudgeted: 5_783,
                    lastMonthOverspent: 0
                ),
                alerts: []
            )
        )

        model.selectedMonth = "2026-06"
        model.expandedGroupIDs = ["bills", "missing"]
        model.beginAssignmentEditing(for: category)
        model.setAssignmentInputMode(.addition)
        model.appendAssignmentDigit(5)
        model.appendAssignmentDigit(0)
        model.appendAssignmentDigit(0)

        let saved = await model.submitAssignment(budgetID: "budget", opening: BudgetActionOpening { 1 }, repository: repository)

        #expect(saved)
        #expect(model.assignmentWorkflow.draft == nil)
        #expect(model.expandedGroupIDs == ["bills"])

        let assignment = try await repository.onlyAssignment()
        #expect(assignment.categoryID == "gas")
        #expect(assignment.budgeted == 5_783)
        #expect(assignment.month == "2026-06")
        #expect(await repository.didAssignFinished())
    }

    @Test func aMonthChangeDuringAnAssignmentKeepsTheNewMonthAndDoesNotReapplyTheDraft() async throws {
        let model = BudgetViewModel(initialBudgetID: "budget")
        let category = try BudgetViewModelFixtures.decodeCategory(budgeted: 5_283)
        let repository = RecordingBudgetRepository(suspendsWrites: true)

        model.selectedMonth = "2026-06"
        model.beginAssignmentEditing(for: category)
        model.appendAssignmentDigit(5)
        let submit = Task { @MainActor in
            await model.submitAssignment(budgetID: "budget", opening: BudgetActionOpening { 1 }, repository: repository)
        }
        await repository.writeEntered.wait()
        model.selectedMonth = "2026-07"
        repository.writeRelease.trip()

        #expect(await submit.value == false)
        #expect(model.selectedMonth == "2026-07")
        // The write committed, so the draft is closed and cannot be repeated.
        #expect(model.assignmentWorkflow.draft == nil)
        #expect(await repository.assignmentCount() == 1)
    }

    @Test func failedAssignmentKeepsDraftOpenWithInlineError() async throws {
        let model = BudgetViewModel(initialBudgetID: "budget")
        let category = try BudgetViewModelFixtures.decodeCategory(budgeted: 5_283)
        let repository = RecordingBudgetRepository(assignError: TestError("refetch failed"))

        model.selectedMonth = "2026-06"
        model.beginAssignmentEditing(for: category)
        model.appendAssignmentDigit(5)
        model.appendAssignmentDigit(0)
        model.appendAssignmentDigit(0)

        let saved = await model.submitAssignment(budgetID: "budget", opening: BudgetActionOpening { 1 }, repository: repository)

        #expect(saved == false)
        #expect(model.assignmentWorkflow.draft?.categoryID == "gas")
        #expect(model.activeAssignmentErrorMessage == "refetch failed")
        #expect(model.canSubmitAssignment)
    }

    @Test func successfulMonthTemplateApplySubmitsCommandAndPreservesExpansion() async throws {
        let model = BudgetViewModel(initialBudgetID: "budget")
        let loadedMonth = LoadedBudgetMonth(
            availableMonths: ["2026-06"],
            selectedMonth: "2026-06",
            month: try BudgetViewModelFixtures.decodeBudgetMonth(
                visibleCategoryBalance: 1_000,
                hiddenCategoryBalance: 0,
                lastMonthOverspent: 0
            ),
            alerts: []
        )
        let repository = RecordingBudgetRepository(loadedMonth: loadedMonth)

        model.selectedMonth = "2026-06"
        model.budgetMonth = try BudgetViewModelFixtures.decodeBudgetMonth(
            visibleCategoryBalance: 11_220,
            hiddenCategoryBalance: 0,
            lastMonthOverspent: 0
        )
        model.expandedGroupIDs = ["bills", "missing"]

        let applied = await model.applyMonthTemplate(.overwrite, budgetID: "budget", opening: BudgetActionOpening { 1 }, repository: repository)

        #expect(applied)
        #expect(model.templateWorkflow.submissionState == .draft)
        #expect(model.expandedGroupIDs == ["bills"])

        let template = try await repository.onlyTemplate()
        #expect(template.command == .overwrite)
        let pending = RecordingBudgetRepository(loadedMonth: loadedMonth, refreshPending: true)
        #expect(await model.applyMonthTemplate(.overwrite, budgetID: "budget", opening: BudgetActionOpening { 1 }, repository: pending))
        #expect(await pending.recordedTemplates().count == 1)
        #expect(await pending.currentMonthReads == 1)
        #expect(model.errorMessage == nil)
        #expect(template.budgetID == "budget")
        #expect(template.month == "2026-06")
        #expect(await repository.didApplyFinished())
    }

    @Test func successfulCategoryTemplateApplyTargetsActiveCategoryAndClosesKeypad() async throws {
        let model = BudgetViewModel(initialBudgetID: "budget")
        let loadedMonth = LoadedBudgetMonth(
            availableMonths: ["2026-06"],
            selectedMonth: "2026-06",
            month: try BudgetViewModelFixtures.decodeBudgetMonth(
                visibleCategoryBalance: 1_000,
                hiddenCategoryBalance: 0,
                lastMonthOverspent: 0
            ),
            alerts: []
        )
        let category = try BudgetViewModelFixtures.decodeCategory(budgeted: 5_283)
        let repository = RecordingBudgetRepository(loadedMonth: loadedMonth)

        model.selectedMonth = "2026-06"
        model.beginAssignmentEditing(for: category)

        let applied = await model.applyCategoryTemplate(budgetID: "budget", opening: BudgetActionOpening { 1 }, repository: repository)

        #expect(applied)
        #expect(model.assignmentWorkflow.draft == nil)

        let template = try await repository.onlyTemplate()
        #expect(template.command == .category("gas"))
        let pending = RecordingBudgetRepository(loadedMonth: loadedMonth, refreshPending: true)
        model.beginAssignmentEditing(for: category)
        #expect(await model.applyCategoryTemplate(budgetID: "budget", opening: BudgetActionOpening { 1 }, repository: pending))
        #expect(await pending.recordedTemplates().count == 1)
        #expect(await pending.currentMonthReads == 1)
        #expect(model.assignmentWorkflow.draft == nil)
        #expect(model.errorMessage == nil)
        #expect(template.month == "2026-06")
        #expect(await repository.didApplyFinished())
    }
}
