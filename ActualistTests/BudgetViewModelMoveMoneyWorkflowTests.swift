import Foundation
import Testing
@testable import Actualist

@MainActor
struct BudgetViewModelMoveMoneyWorkflowTests {
    @Test func shownHiddenCategoriesCanBeginMoveMoneyFromBothEntryPoints() throws {
        let model = BudgetViewModel(initialBudgetID: "budget")
        model.selectedMonth = "2026-06"
        model.budgetMonth = BudgetViewModelFixtures.hiddenActionBudgetMonth()

        let categories = model.budgetMonth?.categoryGroups.flatMap(\.categories) ?? []
        #expect(categories.count == 2)
        for category in categories {
            model.beginAssignmentEditing(for: category)
            model.beginMoveMoney()
            #expect(model.moveMoneyDraft?.focusedCategoryID == category.id)
            model.cancelMoveMoney()
            model.cancelAssignmentEditing()

            model.beginMoveMoney(for: category.id)
            #expect(model.moveMoneyDraft?.focusedCategoryID == category.id)
            model.cancelMoveMoney()
        }
    }

    @Test func moveMoneyForPositiveCategoryAllowsAmountsPastAvailableBalance() throws {
        let model = BudgetViewModel(initialBudgetID: "budget")
        let month = try BudgetViewModelFixtures.decodeBudgetMonth(
            visibleCategoryBalance: 11_220,
            hiddenCategoryBalance: 0,
            lastMonthOverspent: 0
        )
        model.budgetMonth = month

        let category = try #require(month.categoryGroups.first(where: { !$0.isIncome })?.visibleCategories.first)
        model.beginAssignmentEditing(for: category)
        model.beginMoveMoney()

        #expect(model.moveMoneyDraft?.amount == 0)
        #expect(model.moveMoneyDraft?.direction == .outOfFocusedCategory)
        #expect(model.moveMoneySliderSpec().detentAmount == 11_220)
        #expect(
            model.moveMoneySliderSpec().maximumAmount
                == BudgetMoveMoneySliderMetrics.maximumAmount(baselineAmount: 11_220, currentAmount: 0)
        )

        model.moveMoneyWorkflow.setAmountDollars(120, currency: model.currency)
        #expect(model.moveMoneyDraft?.amount == 12_000)

        model.moveMoneyWorkflow.setAmountDollars(-5, currency: model.currency)
        #expect(model.moveMoneyDraft?.amount == 0)
    }

    @Test func moveMoneyForOverspentCategoryDefaultsToCoverAmountIntoFocusedCategory() async throws {
        let model = BudgetViewModel(initialBudgetID: "budget")
        let month = try BudgetViewModelFixtures.decodeBudgetMonth(
            visibleCategoryBalance: -7_693,
            hiddenCategoryBalance: 0,
            counterpartyCategoryBalance: 12_000,
            lastMonthOverspent: 0
        )
        model.budgetMonth = month

        let category = try #require(month.categoryGroups.first(where: { !$0.isIncome })?.visibleCategories.first)
        model.beginAssignmentEditing(for: category)
        model.beginMoveMoney()

        #expect(model.moveMoneyWorkflow.isPresented(from: .budget))
        #expect(!model.moveMoneyWorkflow.isPresented(from: .overspentCover))
        #expect(model.moveMoneyDraft?.direction == .intoFocusedCategory)
        #expect(model.moveMoneyDraft?.amount == 0)
        #expect(model.moveMoneyWorkflow.hasPendingCoverIntro)
        await finishCoverIntro(model)
        #expect(model.moveMoneyDraft?.amount == 0)
        #expect(model.moveMoneyWorkflow.hasPendingCoverIntro)

        model.selectMoveMoneyDestination(.category(id: "utilities", name: "🧹 Utilities"))
        await finishCoverIntro(model)
        #expect(model.moveMoneyDraft?.amount == 7_693)
        #expect(abs(model.moveMoneySliderSpec().amountDollars - 76.93) < 0.001)
        #expect(model.moveMoneySliderDetentFeedback == 1)
        #expect(model.moveMoneySliderSpec().detentAmount == 12_000)
        #expect(
            model.moveMoneySliderSpec().maximumAmount
                == BudgetMoveMoneySliderMetrics.maximumAmount(baselineAmount: 12_000, currentAmount: 7_693)
        )
        #expect(model.canSubmitMoveMoney)
        #expect(model.moveMoneyAvailableDisplayAmount == 0)
        #expect(model.moveMoneyCounterpartyAvailableDisplayAmount() == 4_307)
    }

    @Test func overspentAlertCategoryTapStartsCoverMoveMoneyDraft() async throws {
        let model = BudgetViewModel(initialBudgetID: "budget")
        let month = try BudgetViewModelFixtures.decodeBudgetMonth(
            visibleCategoryBalance: -7_693,
            hiddenCategoryBalance: 0,
            counterpartyCategoryBalance: 12_000,
            lastMonthOverspent: 0
        )
        model.budgetMonth = month

        let option = try #require(model.overspentCategoryOptions.first)
        #expect(model.handleOverspentCategoryTap(option) == .handled)

        // Only the Cover sheet presents its draft, and a late dismissal from the
        // Budget screen's presenter leaves it open.
        #expect(model.moveMoneyWorkflow.isPresented(from: .overspentCover))
        #expect(!model.moveMoneyWorkflow.isPresented(from: .budget))
        model.cancelMoveMoney(from: .budget)
        #expect(option.categoryName == "Mortgage")
        #expect(option.amountText(using: model.currency).contains("76.93"))
        #expect(model.assignmentWorkflow.draft == nil)
        #expect(model.moveMoneyDraft?.focusedCategoryID == option.id)
        #expect(model.moveMoneyDraft?.direction == .intoFocusedCategory)
        #expect(model.moveMoneyDraft?.amount == 0)
        await finishCoverIntro(model)
        #expect(model.moveMoneyDraft?.amount == 0)
    }

    @Test func moveMoneyCoverAmountDoesNotClampToSelectedSourceAvailability() async throws {
        let model = BudgetViewModel(initialBudgetID: "budget")
        let month = try BudgetViewModelFixtures.decodeBudgetMonth(
            visibleCategoryBalance: -7_693,
            hiddenCategoryBalance: 0,
            counterpartyCategoryBalance: 5_000,
            lastMonthOverspent: 0
        )
        model.budgetMonth = month

        let category = try #require(month.categoryGroups.first(where: { !$0.isIncome })?.visibleCategories.first)
        model.beginAssignmentEditing(for: category)
        model.beginMoveMoney()
        model.selectMoveMoneyDestination(.category(id: "utilities", name: "🧹 Utilities"))
        await finishCoverIntro(model)

        #expect(model.moveMoneyDraft?.amount == 7_693)
        #expect(model.moveMoneySliderSpec().detentAmount == 5_000)
        #expect(
            model.moveMoneySliderSpec().maximumAmount
                == BudgetMoveMoneySliderMetrics.maximumAmount(baselineAmount: 5_000, currentAmount: 7_693)
        )
    }

    @Test func moveMoneyDestinationOptionsUseToBudgetAndExcludeSourceCategory() throws {
        let model = BudgetViewModel(initialBudgetID: "budget")
        let month = try BudgetViewModelFixtures.decodeBudgetMonth(
            visibleCategoryBalance: 11_220,
            hiddenCategoryBalance: 0,
            lastMonthOverspent: 0
        )
        model.budgetMonth = month

        let category = try #require(month.categoryGroups.first(where: { !$0.isIncome })?.visibleCategories.first)
        model.beginAssignmentEditing(for: category)
        model.beginMoveMoney()

        #expect(model.toBudgetDestinationOption().title == "To Budget")
        #expect(model.moveMoneyDestinationGroups(matching: "").flatMap(\.options).contains(where: { $0.id == category.id }) == false)
    }

    @Test func moveMoneyCounterpartyBalanceUsesSelectedCategoryAmount() throws {
        let model = BudgetViewModel(initialBudgetID: "budget")
        let month = try BudgetViewModelFixtures.decodeBudgetMonth(
            visibleCategoryBalance: 11_220,
            hiddenCategoryBalance: 0,
            counterpartyCategoryBalance: 5_000,
            lastMonthOverspent: 0
        )
        model.budgetMonth = month

        let category = try #require(month.categoryGroups.first(where: { !$0.isIncome })?.visibleCategories.first)
        model.beginAssignmentEditing(for: category)
        model.beginMoveMoney()
        model.selectMoveMoneyDestination(.category(id: "utilities", name: "🧹 Utilities"))
        model.moveMoneyWorkflow.setAmountDollars(25, currency: model.currency)

        #expect(model.moveMoneyAvailableDisplayAmount == 8_720)
        #expect(model.moveMoneyCounterpartyAvailableDisplayAmount() == 7_500)
    }

    @Test func successfulMoveMoneyToBudgetSubmitsNilDestinationAndClearsEditingState() async throws {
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

        let category = try #require(model.budgetMonth?.categoryGroups.first(where: { !$0.isIncome })?.visibleCategories.first)
        model.beginAssignmentEditing(for: category)
        model.beginMoveMoney()
        model.moveMoneyWorkflow.setAmountDollars(25, currency: model.currency)
        model.selectMoveMoneyDestination(.toBudget)

        let saved = await model.submitMoveMoney(budgetID: "budget", repository: repository)

        #expect(saved)
        #expect(model.moveMoneyDraft == nil)
        #expect(model.assignmentWorkflow.draft == nil)
        #expect(model.expandedGroupIDs == ["bills"])

        let move = try await repository.onlyMove()
        #expect(move.command == BudgetMoveMoneyCommand(
            fromCategoryID: "mortgage",
            toCategoryID: nil,
            amount: 2_500
        ))
        #expect(move.month == "2026-06")
        #expect(await repository.didMoveFinished())
    }

    @Test func aMonthChangeDuringMoveMoneyKeepsTheNewMonthAndClosesTheDraft() async throws {
        let model = BudgetViewModel(initialBudgetID: "budget")
        let repository = RecordingBudgetRepository(suspendsWrites: true)
        model.selectedMonth = "2026-06"
        model.budgetMonth = try BudgetViewModelFixtures.decodeBudgetMonth(
            visibleCategoryBalance: 11_220,
            hiddenCategoryBalance: 0,
            lastMonthOverspent: 0
        )
        let category = try #require(model.budgetMonth?.categoryGroups.first(where: { !$0.isIncome })?.visibleCategories.first)
        model.beginAssignmentEditing(for: category)
        model.beginMoveMoney()
        model.moveMoneyWorkflow.setAmountDollars(25, currency: model.currency)
        model.selectMoveMoneyDestination(.toBudget)

        let submit = Task { @MainActor in
            await model.submitMoveMoney(budgetID: "budget", repository: repository)
        }
        await repository.writeEntered.wait()
        model.selectedMonth = "2026-07"
        repository.writeRelease.trip()

        #expect(await submit.value == false)
        #expect(model.selectedMonth == "2026-07")
        // Money moved once; the draft must not stay resubmittable.
        #expect(model.moveMoneyDraft == nil)
        #expect(await repository.recordedMoves().count == 1)
    }

    /// The Budget screen follows the save's own change signal, so the month
    /// with the move applied can arrive while the Cover's draft still saves.
    @Test(arguments: [false, true])
    func aMonthRefreshedDuringTheCoverSaveKeepsItsPreviewAndPresenter(saveFails: Bool) async throws {
        let refreshed = LoadedBudgetMonth(
            availableMonths: ["2026-06"],
            selectedMonth: "2026-06",
            month: try BudgetViewModelFixtures.decodeBudgetMonth(
                visibleCategoryBalance: 0, hiddenCategoryBalance: 0, toBudget: 4_307, lastMonthOverspent: 0
            ),
            alerts: []
        )
        let repository = RecordingBudgetRepository(
            loadedMonth: refreshed, suspendsWrites: true, moveError: saveFails ? TestError("transfer failed") : nil
        )
        let model = BudgetViewModel(initialBudgetID: "budget")
        model.selectedMonth = "2026-06"
        model.budgetMonth = try BudgetViewModelFixtures.decodeBudgetMonth(
            visibleCategoryBalance: -7_693, hiddenCategoryBalance: 0, toBudget: 12_000, lastMonthOverspent: 0
        )
        _ = model.handleOverspentCategoryTap(try #require(model.overspentCategoryOptions.first))
        model.selectMoveMoneyDestination(.toBudget)
        await finishCoverIntro(model)
        let slider = model.moveMoneySliderSpec()
        #expect(model.moveMoneyCounterpartyAvailableDisplayAmount() == 4_307)

        let submit = Task { @MainActor in
            await model.submitMoveMoney(budgetID: "budget", repository: repository)
        }
        await repository.writeEntered.wait()
        await model.refreshSelectedMonth(budgetID: "budget", repository: repository)

        #expect(model.overspentCategoryOptions.isEmpty)
        #expect(model.moveMoneyWorkflow.isPresented(from: .overspentCover))
        #expect(model.moveMoneyCounterpartyAvailableDisplayAmount() == 4_307)
        #expect(model.moveMoneySliderSpec() == slider)

        repository.writeRelease.trip()
        #expect(await submit.value == !saveFails)
        #expect(model.budgetMonth?.toBudget == 4_307)
        if saveFails {
            // The refreshed month stays; the open draft previews against it again.
            #expect(model.activeMoveMoneyErrorMessage == "transfer failed")
            #expect(model.moveMoneyWorkflow.isPresented(from: .overspentCover))
            #expect(model.moveMoneyCounterpartyAvailableDisplayAmount() == 4_307 - 7_693)
        } else {
            #expect(model.moveMoneyDraft == nil)
        }
    }

    @Test func cancellingTheCoverIntroWhileItSleepsStopsItWithoutChangingTheDraft() async throws {
        let model = try makeMoveMoneyModel(visibleCategoryBalance: -7_693)
        model.selectMoveMoneyDestination(.category(id: "utilities", name: "🧹 Utilities"))
        let entered = TestLatch()
        let release = TestLatch()

        let intro = Task { @MainActor in
            await model.moveMoneyWorkflow.playCoverIntro { _ in
                entered.trip()
                await release.wait()
            }
        }
        await entered.wait()
        intro.cancel()
        release.trip()
        await intro.value

        #expect(model.moveMoneyDraft?.amount == 0)
        #expect(model.moveMoneySliderDetentFeedback == 0)
    }

    @Test func moveMoneyDirectionToggleMovesFromSelectedCategoryIntoFocusedCategory() async throws {
        let model = BudgetViewModel(initialBudgetID: "budget")
        let repository = RecordingBudgetRepository()

        model.selectedMonth = "2026-06"
        model.budgetMonth = try BudgetViewModelFixtures.decodeBudgetMonth(
            visibleCategoryBalance: 7_693,
            hiddenCategoryBalance: 0,
            counterpartyCategoryBalance: 12_000,
            lastMonthOverspent: 0
        )

        let category = try #require(model.budgetMonth?.categoryGroups.first(where: { !$0.isIncome })?.visibleCategories.first)
        model.beginAssignmentEditing(for: category)
        model.beginMoveMoney()
        model.toggleMoveMoneyDirection()
        model.selectMoveMoneyDestination(.category(id: "utilities", name: "🧹 Utilities"))
        model.moveMoneyWorkflow.setAmountDollars(25, currency: model.currency)

        #expect(model.moveMoneyDraft?.direction == .intoFocusedCategory)
        #expect(model.moveMoneySliderSpec().detentAmount == 12_000)
        #expect(
            model.moveMoneySliderSpec().maximumAmount
                == BudgetMoveMoneySliderMetrics.maximumAmount(baselineAmount: 12_000, currentAmount: 2_500)
        )
        #expect(model.moveMoneyAvailableDisplayAmount == 10_193)
        #expect(model.moveMoneyCounterpartyAvailableDisplayAmount() == 9_500)

        let saved = await model.submitMoveMoney(budgetID: "budget", repository: repository)

        #expect(saved)
        let move = try await repository.onlyMove()
        #expect(move.command == BudgetMoveMoneyCommand(
            fromCategoryID: "utilities",
            toCategoryID: "mortgage",
            amount: 2_500
        ))
    }

    @Test func multiDestinationMoveMoneyBuildsOneCommandPerAllocation() async throws {
        let model = BudgetViewModel(initialBudgetID: "budget")
        let repository = RecordingBudgetRepository()

        model.selectedMonth = "2026-06"
        model.budgetMonth = try BudgetViewModelFixtures.decodeBudgetMonth(
            visibleCategoryBalance: 10_000,
            hiddenCategoryBalance: 0,
            counterpartyCategoryBalance: 1_000,
            lastMonthOverspent: 0
        )

        let category = try #require(model.budgetMonth?.categoryGroups.first(where: { !$0.isIncome })?.visibleCategories.first)
        model.beginAssignmentEditing(for: category)
        model.beginMoveMoney()
        model.toggleMoveMoneyDestination(.category(id: "utilities", name: "🧹 Utilities"))
        model.setFocusedMoveMoneyAllocation("utilities")
        model.moveMoneyWorkflow.setAmountDollars(249.29, currency: model.currency)
        model.toggleMoveMoneyDestination(.toBudget)
        model.setFocusedMoveMoneyAllocation("to-budget")
        model.moveMoneyWorkflow.setAmountDollars(100, currency: model.currency)

        #expect(model.moveMoneyDisplayAmount == 34_929)
        #expect(model.moveMoneyAvailableDisplayAmount == -24_929)

        let saved = await model.submitMoveMoney(budgetID: "budget", repository: repository)

        #expect(saved)
        let moves = await repository.recordedMoves()
        #expect(moves.map(\.command) == [
            BudgetMoveMoneyCommand(fromCategoryID: "mortgage", toCategoryID: "utilities", amount: 24_929),
            BudgetMoveMoneyCommand(fromCategoryID: "mortgage", toCategoryID: nil, amount: 10_000)
        ])
    }

    @Test func splittingKeepsTheAlreadyChosenCategoryAndItsAmount() throws {
        let model = try makeMoveMoneyModel(visibleCategoryBalance: 10_000)
        let utilities = BudgetMoveMoneyDestination.category(id: "utilities", name: "🧹 Utilities")
        model.selectMoveMoneyDestination(utilities)
        model.moveMoneyWorkflow.setAmountDollars(25, currency: model.currency)

        model.toggleMoveMoneyDestination(.toBudget)

        let draft = try #require(model.moveMoneyDraft)
        #expect(draft.destination == nil)
        #expect(draft.allocations.map(\.id) == ["utilities", "to-budget"])
        #expect(draft.allocations.map(\.amount) == [2_500, 0])
        #expect(draft.focusedAllocationID == "to-budget")
        #expect(model.isMoveMoneyDestinationSelected(utilities))
    }

    @Test func splittingThenUncheckingTheChosenCategoryLeavesNoneSelected() throws {
        let model = try makeMoveMoneyModel(visibleCategoryBalance: 10_000)
        let utilities = BudgetMoveMoneyDestination.category(id: "utilities", name: "🧹 Utilities")
        model.selectMoveMoneyDestination(utilities)
        model.moveMoneyWorkflow.setAmountDollars(25, currency: model.currency)

        model.toggleMoveMoneyDestination(utilities)
        model.finalizeMoveMoneyDestinationSelection()

        let draft = try #require(model.moveMoneyDraft)
        #expect(draft.destination == nil)
        #expect(draft.allocations.isEmpty)
        #expect(draft.focusedAllocationID == nil)
    }

    @Test func moveMoneyKeypadDigitsApplyToFocusedAllocation() async throws {
        let model = BudgetViewModel(initialBudgetID: "budget")
        model.selectedMonth = "2026-06"
        model.budgetMonth = try BudgetViewModelFixtures.decodeBudgetMonth(
            visibleCategoryBalance: 10_000,
            hiddenCategoryBalance: 0,
            counterpartyCategoryBalance: 1_000,
            lastMonthOverspent: 0
        )

        let category = try #require(model.budgetMonth?.categoryGroups.first(where: { !$0.isIncome })?.visibleCategories.first)
        model.beginAssignmentEditing(for: category)
        model.beginMoveMoney()
        model.toggleMoveMoneyDestination(.category(id: "utilities", name: "🧹 Utilities"))
        model.toggleMoveMoneyDestination(.toBudget)

        model.setFocusedMoveMoneyAllocation("utilities")
        model.appendMoveMoneyDigit(1)
        model.appendMoveMoneyDigit(2)
        model.appendMoveMoneyDigit(3)

        #expect(model.moveMoneyDraft?.allocations.first(where: { $0.id == "utilities" })?.amount == 123)
        #expect(model.moveMoneyDraft?.allocations.first(where: { $0.id == "to-budget" })?.amount == 0)

        model.setFocusedMoveMoneyAllocation("to-budget")
        model.appendMoveMoneyDigit(4)

        #expect(model.moveMoneyDraft?.allocations.first(where: { $0.id == "utilities" })?.amount == 123)
        #expect(model.moveMoneyDraft?.allocations.first(where: { $0.id == "to-budget" })?.amount == 4)
    }

    @Test func failedMoveMoneyKeepsDraftOpenWithInlineError() async throws {
        let model = BudgetViewModel(initialBudgetID: "budget")
        let repository = RecordingBudgetRepository(moveError: TestError("transfer failed"))

        model.selectedMonth = "2026-06"
        model.budgetMonth = try BudgetViewModelFixtures.decodeBudgetMonth(
            visibleCategoryBalance: 11_220,
            hiddenCategoryBalance: 0,
            lastMonthOverspent: 0
        )

        let category = try #require(model.budgetMonth?.categoryGroups.first(where: { !$0.isIncome })?.visibleCategories.first)
        model.beginAssignmentEditing(for: category)
        model.beginMoveMoney()
        model.moveMoneyWorkflow.setAmountDollars(25, currency: model.currency)
        model.selectMoveMoneyDestination(.category(id: "gas", name: "Gas"))

        let saved = await model.submitMoveMoney(budgetID: "budget", repository: repository)

        #expect(saved == false)
        #expect(model.moveMoneyDraft?.focusedCategoryID == "mortgage")
        #expect(model.activeMoveMoneyErrorMessage == "transfer failed")
        #expect(model.canSubmitMoveMoney)
    }

    @Test func moveMoneySliderHoldsAtAvailableThenAllowsOvershootOnNextGesture() throws {
        let model = try makeMoveMoneyModel(visibleCategoryBalance: 11_220)

        model.setMoveMoneySliderEditing(true)
        model.setMoveMoneySliderAmountDollars(50)
        #expect(model.moveMoneyDraft?.amount == 5_000)
        #expect(model.moveMoneySliderDetentFeedback == 0)

        model.setMoveMoneySliderAmountDollars(130)
        #expect(model.moveMoneyDraft?.amount == 11_220)
        #expect(model.moveMoneySliderDetentFeedback == 1)

        model.setMoveMoneySliderAmountDollars(140)
        #expect(model.moveMoneyDraft?.amount == 11_220)
        #expect(model.moveMoneySliderDetentFeedback == 1)

        model.setMoveMoneySliderEditing(false)
        model.setMoveMoneySliderEditing(true)
        model.setMoveMoneySliderAmountDollars(130)
        #expect(model.moveMoneyDraft?.amount == 13_000)
        #expect(model.moveMoneySliderDetentFeedback == 1)
        #expect(model.moveMoneySliderSpec().isOvershooting)
    }

    @Test func moveMoneySliderKeepsDetentWhenFingerLiftsPastAvailable() throws {
        let model = try makeMoveMoneyModel(visibleCategoryBalance: 11_220)

        model.setMoveMoneySliderEditing(true)
        model.setMoveMoneySliderAmountDollars(130)
        #expect(model.moveMoneyDraft?.amount == 11_220)

        model.setMoveMoneySliderEditing(false)
        model.setMoveMoneySliderAmountDollars(model.currency.displayUnits(fromMinorUnits: max(model.moveMoneySliderSpec().maximumAmount, 1)))
        #expect(model.moveMoneyDraft?.amount == 11_220)
        #expect(model.moveMoneySliderDetentFeedback == 1)
    }

    @Test func moveMoneySliderDoesNotExplodeWhenThumbStaysAtMaximum() throws {
        let model = try makeMoveMoneyModel(visibleCategoryBalance: 11_220)
        let scaledAvailable = BudgetMoveMoneySliderMetrics.maximumAmount(
            baselineAmount: 11_220,
            currentAmount: 0
        )

        model.setMoveMoneySliderEditing(true)
        model.setMoveMoneySliderAmountDollars(130)
        model.setMoveMoneySliderEditing(false)
        model.setMoveMoneySliderEditing(true)

        for _ in 0..<40 {
            model.setMoveMoneySliderAmountDollars(model.currency.displayUnits(fromMinorUnits: max(model.moveMoneySliderSpec().maximumAmount, 1)))
        }

        #expect(model.moveMoneyDraft?.amount == scaledAvailable)
        #expect(model.moveMoneySliderSpec().maximumAmount == scaledAvailable)
    }

    @Test func moveMoneyKeypadDoesNotTriggerSliderDetent() throws {
        let model = try makeMoveMoneyModel(visibleCategoryBalance: 11_220)

        model.moveMoneyWorkflow.setAmountDollars(130, currency: model.currency)
        #expect(model.moveMoneyDraft?.amount == 13_000)
        #expect(model.moveMoneySliderDetentFeedback == 0)
        #expect(model.moveMoneySliderSpec().isOvershooting)
    }

    @Test func moveMoneySliderHasNoDetentWhenSourceIsAlreadyNegative() throws {
        let model = try makeMoveMoneyModel(visibleCategoryBalance: -7_693)

        #expect(model.moveMoneyDraft?.direction == .intoFocusedCategory)
        #expect(model.moveMoneySliderSpec().detentAmount == 0)

        model.setMoveMoneySliderEditing(true)
        model.setMoveMoneySliderAmountDollars(20)
        #expect(model.moveMoneyDraft?.amount == 2_000)
        #expect(model.moveMoneySliderDetentFeedback == 0)
    }

    @Test func splitMoveMoneySliderDetentUsesRemainingSourceAvailable() throws {
        let model = try makeMoveMoneyModel(visibleCategoryBalance: 10_000)

        model.toggleMoveMoneyDestination(.category(id: "utilities", name: "🧹 Utilities"))
        model.toggleMoveMoneyDestination(.toBudget)
        model.setFocusedMoveMoneyAllocation("utilities")
        model.moveMoneyWorkflow.setAmountDollars(60, currency: model.currency)

        let remaining = model.moveMoneySliderSpec(for: "to-budget")
        #expect(remaining.detentAmount == 4_000)
        #expect(
            remaining.maximumAmount
                == BudgetMoveMoneySliderMetrics.maximumAmount(baselineAmount: 10_000, currentAmount: 0)
        )

        model.setMoveMoneySliderEditing(true, allocationID: "to-budget")
        model.setMoveMoneySliderAmountDollars(80, allocationID: "to-budget")
        #expect(model.moveMoneyDraft?.allocations.first(where: { $0.id == "to-budget" })?.amount == 4_000)
        #expect(model.moveMoneySliderDetentFeedback == 1)
    }

    @Test func draggingOneSplitLineLeavesTheOtherLinesScaleAlone() throws {
        let model = try makeMoveMoneyModel(visibleCategoryBalance: 10_000)
        model.toggleMoveMoneyDestination(.category(id: "utilities", name: "🧹 Utilities"))
        model.toggleMoveMoneyDestination(.toBudget)
        let before = model.moveMoneySliderSpec(for: "to-budget")

        model.setMoveMoneySliderEditing(true, allocationID: "utilities")
        model.setMoveMoneySliderAmountDollars(60, allocationID: "utilities")
        model.setMoveMoneySliderEditing(false, allocationID: "utilities")

        let after = model.moveMoneySliderSpec(for: "to-budget")
        #expect(after.maximumAmount == before.maximumAmount)
        #expect(after.maximumAmount == model.moveMoneySliderSpec(for: "utilities").maximumAmount)
        #expect(after.detentAmount == 4_000)
    }

    @Test func splitLinesShowTheirOwnEndingBalance() throws {
        let model = BudgetViewModel(initialBudgetID: "budget")
        let month = try BudgetViewModelFixtures.decodeBudgetMonth(
            visibleCategoryBalance: 10_000,
            hiddenCategoryBalance: 0,
            toBudget: 500,
            counterpartyCategoryBalance: 1_000,
            lastMonthOverspent: 0
        )
        model.budgetMonth = month
        let category = try #require(month.categoryGroups.first(where: { !$0.isIncome })?.visibleCategories.first)
        model.beginAssignmentEditing(for: category)
        model.beginMoveMoney()

        model.toggleMoveMoneyDestination(.category(id: "utilities", name: "🧹 Utilities"))
        model.moveMoneyWorkflow.setAmountDollars(25, currency: model.currency)
        model.toggleMoveMoneyDestination(.toBudget)
        model.moveMoneyWorkflow.setAmountDollars(10, currency: model.currency)

        #expect(model.moveMoneyCounterpartyAvailableDisplayAmount(for: "utilities") == 3_500)
        #expect(model.moveMoneyCounterpartyAvailableDisplayAmount(for: "to-budget") == 1_500)
        #expect(model.moveMoneyCounterpartyAvailableDisplayAmount(for: "missing") == 0)

        model.toggleMoveMoneyDirection()

        // The direction button reopens the picker only without a counterparty.
        #expect(model.moveMoneyDraft?.hasCounterparty == true)
        #expect(model.moveMoneyDraft?.allocations.map(\.amount) == [2_500, 1_000])
        #expect(model.moveMoneyCounterpartyAvailableDisplayAmount(for: "utilities") == -1_500)
        #expect(model.moveMoneyCounterpartyAvailableDisplayAmount(for: "to-budget") == -500)
    }

    @Test func overspentCoverIntroStartsAtZeroAndLandsOnCoverAmount() async throws {
        let model = try makeMoveMoneyModel(visibleCategoryBalance: -7_693)

        #expect(model.moveMoneyDraft?.amount == 0)
        #expect(model.moveMoneyWorkflow.hasPendingCoverIntro)
        #expect(model.moveMoneySliderDetentFeedback == 0)

        await finishCoverIntro(model)
        #expect(model.moveMoneyDraft?.amount == 0)
        #expect(model.moveMoneyWorkflow.hasPendingCoverIntro)

        model.selectMoveMoneyDestination(.category(id: "utilities", name: "🧹 Utilities"))
        await finishCoverIntro(model)

        #expect(model.moveMoneyDraft?.amount == 7_693)
        #expect(model.moveMoneyWorkflow.hasPendingCoverIntro == false)
        #expect(model.moveMoneySliderDetentFeedback == 1)
        #expect(model.moveMoneyAvailableDisplayAmount == 0)
    }

    @Test func grabbingTheSliderCancelsTheOverspentCoverIntro() async throws {
        let model = try makeMoveMoneyModel(visibleCategoryBalance: -7_693)
        model.selectMoveMoneyDestination(.category(id: "utilities", name: "🧹 Utilities"))

        await model.moveMoneyWorkflow.playCoverIntro { _ in
            await MainActor.run {
                if (model.moveMoneyDraft?.amount ?? 0) > 0 {
                    model.setMoveMoneySliderEditing(true)
                }
            }
        }

        let amount = try #require(model.moveMoneyDraft?.amount)
        #expect(amount > 0)
        #expect(amount < 7_693)
        #expect(model.moveMoneySliderDetentFeedback == 0)
        #expect(model.moveMoneyWorkflow.hasPendingCoverIntro == false)
    }

    private func finishCoverIntro(_ model: BudgetViewModel) async {
        await model.moveMoneyWorkflow.playCoverIntro(sleep: { _ in })
    }

    private func makeMoveMoneyModel(visibleCategoryBalance: Int) throws -> BudgetViewModel {
        let model = BudgetViewModel(initialBudgetID: "budget")
        let month = try BudgetViewModelFixtures.decodeBudgetMonth(
            visibleCategoryBalance: visibleCategoryBalance,
            hiddenCategoryBalance: 0,
            lastMonthOverspent: 0
        )
        model.budgetMonth = month
        let category = try #require(month.categoryGroups.first(where: { !$0.isIncome })?.visibleCategories.first)
        model.beginAssignmentEditing(for: category)
        model.beginMoveMoney()
        return model
    }
}
