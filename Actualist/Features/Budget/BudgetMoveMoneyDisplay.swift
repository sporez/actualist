import Foundation

/// Move Money labels and amounts, with the sample-values privacy mode applied.
/// Seeds are stable per draft/row so a re-render shows the same sample figure.
struct BudgetMoveMoneyDisplay {
    let isPrivacyModeEnabled: Bool
    let currency: BudgetCurrency

    func focusedCategoryName(_ draft: BudgetMoveMoneyDraft) -> String {
        guard isPrivacyModeEnabled else {
            return draft.focusedCategoryName.actualistCategoryNameParts.name
        }
        return PrivacyDisplay.sampleName(for: .category, id: draft.focusedCategoryID)
    }

    func headerAmountText(_ draft: BudgetMoveMoneyDraft, amount: Int) -> String {
        money(amount, seed: "move-header-\(draft.focusedCategoryID)")
    }

    func amountText(_ draft: BudgetMoveMoneyDraft, amount: Int) -> String {
        editableMoney(amount, seed: "move-display-\(draft.focusedCategoryID)-\(amount)")
    }

    func counterpartyAvailableText(_ draft: BudgetMoveMoneyDraft, amount: Int) -> String {
        money(amount, seed: "move-counterparty-\(draft.focusedCategoryID)")
    }

    func allocationCounterpartyAvailableText(_ allocation: BudgetMoveMoneyAllocation, amount: Int) -> String {
        money(amount, seed: "move-allocation-counterparty-\(allocation.id)")
    }

    func destinationTitle(for draft: BudgetMoveMoneyDraft) -> String {
        if !draft.allocations.isEmpty {
            return draft.allocations.count == 1 ? allocationTitle(draft.allocations[0]) : "Selected Categories"
        }
        guard let destination = draft.destination else {
            return "Select Category"
        }
        return destinationTitle(destination)
    }

    func allocationTitle(_ allocation: BudgetMoveMoneyAllocation) -> String {
        destinationTitle(allocation.destination)
    }

    func allocationAmountText(_ allocation: BudgetMoveMoneyAllocation) -> String {
        editableMoney(allocation.amount, seed: "move-allocation-\(allocation.id)-\(allocation.amount)")
    }

    /// What VoiceOver reads for a slider. With Sample Values on it is the row's
    /// masked amount, so the real figure never reaches the accessibility tree.
    func sliderAccessibilityValue(_ spec: BudgetMoveMoneySliderSpec, amountText: String) -> String {
        let amount = isPrivacyModeEnabled ? amountText : currency.formatted(spec.amount)
        return spec.isOvershooting ? "\(amount), past available" : amount
    }

    func groupName(_ group: BudgetMoveMoneyDestinationGroup) -> String {
        guard isPrivacyModeEnabled else {
            return group.name
        }
        return PrivacyDisplay.sampleName(for: .categoryGroup, id: group.id)
    }

    func optionTitle(_ option: BudgetMoveMoneyDestinationOption) -> String {
        guard isPrivacyModeEnabled else {
            return option.title
        }
        return destinationTitle(option.destination)
    }

    func optionValueText(_ option: BudgetMoveMoneyDestinationOption) -> String {
        guard isPrivacyModeEnabled else {
            return option.valueText
        }
        return money(option.amount, seed: "move-option-\(option.id)")
    }

    private func destinationTitle(_ destination: BudgetMoveMoneyDestination) -> String {
        guard isPrivacyModeEnabled else {
            return destination.title
        }
        switch destination {
        case .toBudget:
            return "To Budget"
        case .category(let id, _):
            return PrivacyDisplay.sampleName(for: .category, id: id)
        }
    }

    /// An amount the number pad edits, with any stored fraction of a yen shown.
    private func editableMoney(_ amount: Int, seed: String) -> String {
        PrivacyDisplay.text(
            amount, enabled: isPrivacyModeEnabled, seed: seed,
            currency: currency.showingStoredFraction(of: amount)
        )
    }

    private func money(_ amount: Int, seed: String) -> String {
        PrivacyDisplay.text(amount, enabled: isPrivacyModeEnabled, seed: seed, currency: currency)
    }
}
