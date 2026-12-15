import Foundation
import Observation

@MainActor
@Observable
final class BudgetMoveMoneyWorkflow {
    private static let maximumUserAmountMinorUnits = Money.maximumUserAmountMinorUnits

    private(set) var draft: BudgetMoveMoneyDraft?
    struct Context: Equatable {
        let id = UUID()
        let budgetID: String
        let month: String
        let modeIdentity: BudgetModeIdentity?
        let categoryID: String
    }
    private var capturedContext: Context?
    /// The surface that started the draft. Only it presents Move Money, for
    /// the draft's whole life, so a second presenter never queues a copy.
    enum Origin: Equatable { case budget, overspentCover }
    private var origin = Origin.budget
    /// The month a save was confirmed on. While the save runs, a refreshed
    /// month can already include the move, so the preview keeps this one.
    private struct ProjectionBasis {
        let budgetMonth: BudgetMonth?
        let visibleGroups: [BudgetMonthCategoryGroup]
    }
    private var submittedBasis: ProjectionBasis?
    private var sliderDetent = BudgetMoveMoneySliderDetent()
    private var coverIntroTarget: Int?
    @ObservationIgnored private var coverIntroGeneration = OperationGeneration()

    var context: Context? { draft == nil ? nil : capturedContext }
    func invalidate() {
        cancelCoverIntro()
        capturedContext = nil
        submittedBasis = nil
        draft = nil
    }
    func reconcile(budgetID: String, month: String? = nil, modeIdentity: BudgetModeIdentity? = nil) {
        guard let context else { return }
        guard context.budgetID == budgetID,
              month == nil || context.month == month,
              modeIdentity == nil || context.modeIdentity == modeIdentity else {
            invalidate()
            return
        }
    }

    var isPresented: Bool {
        draft != nil
    }

    func isPresented(from origin: Origin) -> Bool {
        draft != nil && self.origin == origin
    }

    var canSubmit: Bool {
        guard let draft else {
            return false
        }

        if !draft.allocations.isEmpty {
            return draft.validatedTotalAllocatedAmount.map { $0 > 0 } == true
                && !draft.isSubmitting
        }

        return draft.amount > 0 && draft.destination != nil && !draft.isSubmitting
    }

    var isSubmitting: Bool {
        draft?.isSubmitting == true
    }

    var errorMessage: String? {
        guard let draft,
              case .failed(let message) = draft.submissionState else {
            return nil
        }

        return message
    }

    func amountDollars(using currency: BudgetCurrency) -> Double {
        guard let draft else {
            return 0
        }

        if let allocation = focusedAllocation(in: draft) {
            return currency.displayUnits(fromMinorUnits: allocation.amount)
        }

        return currency.displayUnits(fromMinorUnits: draft.amount)
    }

    var displayAmount: Int {
        guard let draft else {
            return 0
        }

        return draft.allocations.isEmpty ? draft.amount : draft.totalAllocatedAmount
    }

    var sliderDetentFeedback: Int {
        sliderDetent.bumpCount
    }

    var hasPendingCoverIntro: Bool {
        coverIntroTarget != nil
    }

    func begin(
        for category: BudgetMonthCategory,
        origin: Origin = .budget,
        budgetID: String? = nil,
        month: String? = nil,
        modeIdentity: BudgetModeIdentity? = nil
    ) {
        guard draft?.isSubmitting != true else {
            return
        }

        var newDraft = BudgetMoveMoneyDraft(
            focusedCategoryID: category.id,
            focusedCategoryName: category.name,
            focusedAvailable: category.balance
        )
        cancelCoverIntro()
        if category.balance < 0 {
            newDraft.direction = .intoFocusedCategory
            coverIntroTarget = Int(clamping: category.balance.magnitude)
        }

        sliderDetent = BudgetMoveMoneySliderDetent()
        self.origin = origin
        capturedContext = budgetID.flatMap { budget in
            month.map {
                Context(
                    budgetID: budget,
                    month: $0,
                    modeIdentity: modeIdentity,
                    categoryID: category.id
                )
            }
        }
        draft = newDraft
    }

    /// With an `origin`, only a draft that surface started is cancelled, so a
    /// late dismissal from one presenter never closes the other's draft.
    func cancel(from origin: Origin? = nil) {
        guard draft?.isSubmitting != true, origin.map({ $0 == self.origin }) ?? true else {
            return
        }

        cancelCoverIntro()
        sliderDetent = BudgetMoveMoneySliderDetent()
        capturedContext = nil
        submittedBasis = nil
        draft = nil
    }

    func playCoverIntro(
        currency: BudgetCurrency = .usd,
        sleep: (@Sendable (UInt64) async -> Void)? = nil
    ) async {
        guard let target = coverIntroTarget, target > 0 else {
            return
        }
        guard draft?.destination != nil, draft?.allocations.isEmpty == true else {
            return
        }

        coverIntroTarget = nil
        let generation = coverIntroGeneration.current
        // A cancelled sleep returns at once; Task.isCancelled after each wait
        // stops the intro instead of running the remaining steps instantly.
        let sleep = sleep ?? { nanoseconds in
            do { try await Task.sleep(nanoseconds: nanoseconds) } catch {}
        }

        await sleep(BudgetMoveMoneyCoverIntro.startDelayNanoseconds)
        guard !Task.isCancelled, coverIntroGeneration.isCurrent(generation, requiringNotCancelled: false), draft != nil else {
            return
        }

        for step in 1...BudgetMoveMoneyCoverIntro.stepCount {
            await sleep(
                BudgetMoveMoneyCoverIntro.animationNanoseconds
                    / UInt64(BudgetMoveMoneyCoverIntro.stepCount)
            )
            guard !Task.isCancelled,
                  coverIntroGeneration.isCurrent(generation, requiringNotCancelled: false),
                  var draft = editableDraft else {
                return
            }
            setFocusedAmount(
                BudgetMoveMoneyCoverIntro.amount(
                    progress: Double(step) / Double(BudgetMoveMoneyCoverIntro.stepCount),
                    target: target,
                    currency: currency
                ),
                draft: &draft
            )
            self.draft = draft
        }

        guard !Task.isCancelled, coverIntroGeneration.isCurrent(generation, requiringNotCancelled: false) else {
            return
        }
        sliderDetent.registerLandingBump()
    }

    private func cancelCoverIntro() {
        coverIntroGeneration.begin()
        coverIntroTarget = nil
    }

    func setAmountDollars(_ value: Double, currency: BudgetCurrency) {
        cancelCoverIntro()
        guard var draft = editableDraft else {
            return
        }

        guard let amount = sliderMinorUnits(from: value, currency: currency) else {
            return
        }
        setFocusedAmount(amount, draft: &draft)
        self.draft = draft
    }

    func setSliderEditing(
        _ isEditing: Bool,
        allocationID: String? = nil,
        budgetMonth: BudgetMonth?,
        visibleGroups: [BudgetMonthCategoryGroup]
    ) {
        guard draft != nil else {
            return
        }

        let detent = detentAmount(
            for: allocationID,
            budgetMonth: budgetMonth,
            visibleGroups: visibleGroups
        )
        let amount = sliderAmount(for: allocationID)
        if isEditing {
            cancelCoverIntro()
            sliderDetent.beginEditing(
                sliderID: sliderID(for: allocationID),
                amount: amount,
                detentAmount: detent
            )
        } else {
            sliderDetent.endEditing(amount: amount, detentAmount: detent)
        }
    }

    func setSliderAmountDollars(
        _ value: Double,
        allocationID: String? = nil,
        budgetMonth: BudgetMonth?,
        visibleGroups: [BudgetMonthCategoryGroup],
        currency: BudgetCurrency
    ) {
        // Ignore the trailing set SwiftUI Slider sends after finger-up. That
        // value is the raw touch location, not the committed detent amount.
        guard editableDraft != nil, sliderDetent.isEditing else {
            return
        }

        guard var draft = editableDraft else {
            return
        }

        if let allocationID {
            guard draft.allocations.contains(where: { $0.id == allocationID }) else {
                return
            }
            draft.focusedAllocationID = allocationID
            self.draft = draft
        }

        guard let proposed = sliderMinorUnits(from: value, currency: currency) else {
            return
        }

        let detent = detentAmount(
            for: allocationID,
            budgetMonth: budgetMonth,
            visibleGroups: visibleGroups
        )
        let amount = sliderDetent.apply(proposedAmount: proposed, detentAmount: detent)
        guard var updated = editableDraft else {
            return
        }
        setFocusedAmount(amount, draft: &updated)
        self.draft = updated
    }

    func appendDigit(_ digit: Int, currency: BudgetCurrency) {
        cancelCoverIntro()
        guard var draft = editableDraft,
              (0...9).contains(digit) else {
            return
        }

        let typed = BudgetMoneyInputFormat.digitFieldText(minorUnits: focusedAmount(in: draft), currency: currency)
        guard let amount = BudgetMoneyInputFormat.digitFieldMinorUnits(typed + String(digit), currency: currency),
              amount <= Self.maximumUserAmountMinorUnits else {
            return
        }
        setFocusedAmount(amount, draft: &draft)
        self.draft = draft
    }

    func deleteDigit(currency: BudgetCurrency) {
        cancelCoverIntro()
        guard var draft = editableDraft else {
            return
        }

        let typed = BudgetMoneyInputFormat.digitFieldText(minorUnits: focusedAmount(in: draft), currency: currency)
        guard let amount = BudgetMoneyInputFormat.digitFieldMinorUnits(String(typed.dropLast()), currency: currency) else {
            return
        }
        setFocusedAmount(amount, draft: &draft)
        self.draft = draft
    }

    func clearAmount() {
        cancelCoverIntro()
        guard var draft = editableDraft else {
            return
        }

        setFocusedAmount(0, draft: &draft)
        self.draft = draft
    }

    func selectDestination(_ destination: BudgetMoveMoneyDestination) {
        guard var draft = editableDraft else {
            return
        }

        draft.destination = destination
        draft.allocations = []
        draft.focusedAllocationID = nil
        setAmount(draft.amount, draft: &draft)
        sliderDetent.reset()
        self.draft = draft
    }

    func toggleDestination(_ destination: BudgetMoveMoneyDestination) {
        cancelCoverIntro()
        guard var draft = editableDraft else {
            return
        }

        // Split mode starts from the single category already chosen, which
        // the picker shows as checked, so it stays part of the split.
        if draft.allocations.isEmpty, let current = draft.destination {
            draft.allocations = [
                BudgetMoveMoneyAllocation(id: current.id, destination: current, amount: draft.amount)
            ]
            draft.focusedAllocationID = current.id
        }
        draft.destination = nil
        if let index = draft.allocations.firstIndex(where: { $0.id == destination.id }) {
            draft.allocations.remove(at: index)
            if draft.focusedAllocationID == destination.id {
                draft.focusedAllocationID = draft.allocations.last?.id
            }
        } else {
            draft.allocations.append(
                BudgetMoveMoneyAllocation(
                    id: destination.id,
                    destination: destination,
                    amount: 0
                )
            )
            draft.focusedAllocationID = destination.id
        }

        sliderDetent.reset()
        self.draft = draft
    }

    func isDestinationSelected(_ destination: BudgetMoveMoneyDestination) -> Bool {
        draft?.allocations.contains { $0.id == destination.id } == true
    }

    func finalizeDestinationSelection() {
        guard var draft = editableDraft else {
            return
        }

        if draft.allocations.count == 1, let allocation = draft.allocations.first {
            draft.destination = allocation.destination
            draft.amount = allocation.amount
            draft.allocations = []
            draft.focusedAllocationID = nil
        }

        self.draft = draft
    }

    func setFocusedAllocation(_ id: String) {
        guard var draft = editableDraft,
              draft.allocations.contains(where: { $0.id == id }) else {
            return
        }

        draft.focusedAllocationID = id
        self.draft = draft
    }

    func toggleDirection() {
        cancelCoverIntro()
        guard var draft = editableDraft else {
            return
        }

        draft.direction = draft.direction.toggled
        setAmount(draft.amount, draft: &draft)
        draft.allocations = draft.allocations.map { allocation in
            var updated = allocation
            updated.amount = max(0, updated.amount)
            return updated
        }
        sliderDetent.reset()
        self.draft = draft
    }

    func sliderSpec(
        for allocationID: String? = nil,
        budgetMonth: BudgetMonth?,
        visibleGroups: [BudgetMonthCategoryGroup],
        currency: BudgetCurrency
    ) -> BudgetMoveMoneySliderSpec {
        BudgetMoveMoneySliderSpec(
            amount: sliderAmount(for: allocationID),
            detentAmount: detentAmount(
                for: allocationID,
                budgetMonth: budgetMonth,
                visibleGroups: visibleGroups
            ),
            maximumAmount: maximumAmount(
                for: allocationID,
                budgetMonth: budgetMonth,
                visibleGroups: visibleGroups,
                currency: currency
            ),
            currency: currency
        )
    }

    private func sliderMinorUnits(from value: Double, currency: BudgetCurrency) -> Int? {
        guard let exact = currency.minorUnits(fromDisplay: max(0, value)),
              exact <= Self.maximumUserAmountMinorUnits else {
            return nil
        }
        return currency.snappedToTypedUnit(exact)
    }

    func maximumAmount(
        for allocationID: String? = nil,
        budgetMonth: BudgetMonth?,
        visibleGroups: [BudgetMonthCategoryGroup],
        currency: BudgetCurrency = .usd
    ) -> Int {
        guard let draft else {
            return 0
        }

        let basis = projectionBasis(budgetMonth: budgetMonth, visibleGroups: visibleGroups)
        return BudgetMoveMoneySliderMetrics.maximumAmount(
            baselineAmount: draft.scaleBaseline(
                for: allocationID,
                budgetMonth: basis.budgetMonth,
                visibleGroups: basis.visibleGroups
            ),
            currentAmount: sliderAmount(for: allocationID),
            currency: currency
        )
    }

    func detentAmount(
        for allocationID: String? = nil,
        budgetMonth: BudgetMonth?,
        visibleGroups: [BudgetMonthCategoryGroup]
    ) -> Int {
        guard let draft else {
            return 0
        }

        let basis = projectionBasis(budgetMonth: budgetMonth, visibleGroups: visibleGroups)
        return max(
            0,
            draft.payingAvailable(
                for: allocationID,
                budgetMonth: basis.budgetMonth,
                visibleGroups: basis.visibleGroups
            )
        )
    }

    func availableDisplayAmount() -> Int {
        guard let draft else {
            return 0
        }

        switch draft.direction {
        case .outOfFocusedCategory:
            return draft.focusedAvailable.subtractingClamped(displayAmount)
        case .intoFocusedCategory:
            return draft.focusedAvailable.addingClamped(displayAmount)
        }
    }

    /// The balance the other category ends at: the single destination, or
    /// the split line named by `allocationID`.
    func counterpartyAvailableDisplayAmount(
        for allocationID: String? = nil,
        budgetMonth: BudgetMonth?,
        visibleGroups: [BudgetMonthCategoryGroup]
    ) -> Int {
        guard let draft else {
            return 0
        }

        let counterparty: (destination: BudgetMoveMoneyDestination, amount: Int)
        if let allocationID {
            guard let allocation = draft.allocations.first(where: { $0.id == allocationID }) else {
                return 0
            }
            counterparty = (allocation.destination, allocation.amount)
        } else {
            guard let destination = draft.destination else {
                return 0
            }
            counterparty = (destination, draft.amount)
        }

        let basis = projectionBasis(budgetMonth: budgetMonth, visibleGroups: visibleGroups)
        let destinationAvailable = BudgetMoveMoneyDraft.availableAmount(
            for: counterparty.destination,
            budgetMonth: basis.budgetMonth,
            visibleGroups: basis.visibleGroups
        )
        switch draft.direction {
        case .outOfFocusedCategory:
            return destinationAvailable.addingClamped(counterparty.amount)
        case .intoFocusedCategory:
            return destinationAvailable.subtractingClamped(counterparty.amount)
        }
    }

    func destinationGroups(
        matching searchText: String,
        visibleGroups: [BudgetMonthCategoryGroup],
        currency: BudgetCurrency
    ) -> [BudgetMoveMoneyDestinationGroup] {
        guard let focusedID = draft?.focusedCategoryID else {
            return []
        }

        let trimmedSearch = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        return visibleGroups.compactMap { group in
            let options = group.visibleCategories.compactMap { category -> BudgetMoveMoneyDestinationOption? in
                guard category.id != focusedID else {
                    return nil
                }

                let title = category.name.actualistCategoryNameParts.name
                if !trimmedSearch.isEmpty,
                   !title.localizedCaseInsensitiveContains(trimmedSearch),
                   !group.name.localizedCaseInsensitiveContains(trimmedSearch) {
                    return nil
                }

                return BudgetMoveMoneyDestinationOption(
                    id: category.id,
                    title: title,
                    amount: category.balance,
                    valueText: currency.formatted(category.balance),
                    destination: .category(id: category.id, name: category.name)
                )
            }

            guard !options.isEmpty else {
                return nil
            }

            return BudgetMoveMoneyDestinationGroup(
                id: group.id,
                name: group.name,
                options: options
            )
        }
    }

    func submit(
        selectedMonth: String,
        budgetID: String,
        budgetMonth: BudgetMonth?,
        visibleGroups: [BudgetMonthCategoryGroup],
        repository: any BudgetRepositoryProtocol
    ) async -> BudgetDraftSubmission.Completion? {
        guard let context,
              context.budgetID == budgetID,
              context.month == selectedMonth,
              var draft,
              !draft.isSubmitting else {
            return nil
        }

        let commands = draft.commands
        guard !commands.isEmpty else {
            return nil
        }

        draft.submissionState = .submitting
        submittedBasis = ProjectionBasis(budgetMonth: budgetMonth, visibleGroups: visibleGroups)
        self.draft = draft

        let outcome = await BudgetDraftSubmission.run(
            context: context,
            modeIdentity: context.modeIdentity,
            currentContext: { self.context },
            markRefetching: { [weak self] in self?.markRefetching(for: context) }
        ) { didMove in
            try await repository.moveMoneyAndRefresh(
                expectedMode: context.modeIdentity,
                commands: commands,
                budgetID: budgetID,
                month: selectedMonth,
                didMove: didMove
            )
        }
        // Every outcome but `.superseded` still belongs to this draft's
        // context, so only those release the basis; a superseded save's
        // context was already invalidated, and a newer save owns the basis.
        switch outcome {
        case .superseded:
            return nil
        case .invalidated:
            invalidate()
            return nil
        case .loaded(let loadedMonth):
            submittedBasis = nil
            self.draft = nil
            return .loaded(loadedMonth)
        case .committedRefreshPending:
            submittedBasis = nil
            self.draft = nil
            return .refreshPending
        case .failed(let state):
            submittedBasis = nil
            draft.submissionState = state
            self.draft = draft
            return nil
        }
    }

    private func markRefetching(for context: Context) {
        guard var currentDraft = draft, self.context == context else { return }
        currentDraft.submissionState = .refetching
        draft = currentDraft
    }

    private func projectionBasis(
        budgetMonth: BudgetMonth?,
        visibleGroups: [BudgetMonthCategoryGroup]
    ) -> ProjectionBasis {
        if draft?.isSubmitting == true, let submittedBasis { return submittedBasis }
        return ProjectionBasis(budgetMonth: budgetMonth, visibleGroups: visibleGroups)
    }

    private var editableDraft: BudgetMoveMoneyDraft? {
        guard let draft,
              !draft.isSubmitting else {
            return nil
        }

        return draft
    }

    private func setAmount(_ amount: Int, draft: inout BudgetMoveMoneyDraft) {
        draft.amount = max(0, amount)
    }

    private func setFocusedAmount(_ amount: Int, draft: inout BudgetMoveMoneyDraft) {
        let amount = max(0, amount)
        guard !draft.allocations.isEmpty else {
            setAmount(amount, draft: &draft)
            return
        }

        let focusedID = draft.focusedAllocationID ?? draft.allocations.last?.id
        guard let focusedID,
              let index = draft.allocations.firstIndex(where: { $0.id == focusedID }) else {
            return
        }

        draft.focusedAllocationID = focusedID
        draft.allocations[index].amount = amount
    }

    private func focusedAmount(in draft: BudgetMoveMoneyDraft) -> Int {
        focusedAllocation(in: draft)?.amount ?? draft.amount
    }

    private func focusedAllocation(in draft: BudgetMoveMoneyDraft) -> BudgetMoveMoneyAllocation? {
        let focusedID = draft.focusedAllocationID ?? draft.allocations.last?.id
        guard let focusedID else {
            return nil
        }

        return draft.allocations.first { $0.id == focusedID }
    }

    private func sliderID(for allocationID: String?) -> String {
        allocationID ?? draft?.destination?.id ?? "single"
    }

    private func sliderAmount(for allocationID: String?) -> Int {
        guard let draft else {
            return 0
        }

        if let allocationID,
           let allocation = draft.allocations.first(where: { $0.id == allocationID }) {
            return allocation.amount
        }

        return focusedAmount(in: draft)
    }
}
