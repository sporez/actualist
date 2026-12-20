import Foundation
import Observation

@MainActor
@Observable
final class BudgetCategoryOrganizationWorkflow {
    private enum Submission { case ready, writing, saved }
    private var submission: Submission = .ready

    var isSubmitting: Bool { submission != .ready }
    private(set) var errorMessage: String?

    /// A successful draft stays spent through onSaved until sheet teardown.
    func cancel() {
        guard submission != .writing else { return }
        submission = .ready
        errorMessage = nil
    }

    func createCategory(
        name: String,
        group: BudgetMonthCategoryGroup,
        isTrackingBudget: Bool,
        selectedMonth: String?,
        budgetID: String?,
        repository: any BudgetCategoryLifecycleRepositoryProtocol
    ) async -> BudgetDraftSubmission.Completion? {
        guard isTrackingBudget || !group.isIncome else {
            errorMessage = "Income categories cannot be changed in this type of budget."
            return nil
        }
        guard let name = validatedName(name, kind: "Category") else { return nil }
        return await submit(selectedMonth: selectedMonth, budgetID: budgetID) { month, budgetID in
            try await repository.createCategoryAndRefresh(
                name: name, groupID: group.id, budgetID: budgetID, month: month
            )
        }
    }

    func createGroup(
        name: String,
        selectedMonth: String?,
        budgetID: String?,
        repository: any BudgetCategoryLifecycleRepositoryProtocol
    ) async -> BudgetDraftSubmission.Completion? {
        guard let name = validatedName(name, kind: "Category group") else { return nil }
        return await submit(selectedMonth: selectedMonth, budgetID: budgetID) { month, budgetID in
            try await repository.createCategoryGroupAndRefresh(name: name, budgetID: budgetID, month: month)
        }
    }

    func renameCategory(
        _ category: BudgetMonthCategory,
        name: String,
        isTrackingBudget: Bool,
        selectedMonth: String?,
        budgetID: String?,
        repository: any BudgetCategoryLifecycleRepositoryProtocol
    ) async -> BudgetDraftSubmission.Completion? {
        guard isTrackingBudget || !category.isIncome else {
            errorMessage = "Income categories cannot be changed in this type of budget."
            return nil
        }
        guard let name = validatedName(name, kind: "Category"), name != category.name else { return nil }
        return await submit(selectedMonth: selectedMonth, budgetID: budgetID) { month, budgetID in
            try await repository.renameCategoryAndRefresh(
                categoryID: category.id, name: name, budgetID: budgetID, month: month
            )
        }
    }

    func renameGroup(
        _ group: BudgetMonthCategoryGroup,
        name: String,
        isTrackingBudget: Bool,
        selectedMonth: String?,
        budgetID: String?,
        repository: any BudgetCategoryLifecycleRepositoryProtocol
    ) async -> BudgetDraftSubmission.Completion? {
        guard isTrackingBudget || !group.isIncome else {
            errorMessage = "Income groups cannot be changed in this type of budget."
            return nil
        }
        guard let name = validatedName(name, kind: "Category group"), name != group.name else { return nil }
        return await submit(selectedMonth: selectedMonth, budgetID: budgetID) { month, budgetID in
            try await repository.renameCategoryGroupAndRefresh(
                groupID: group.id, name: name, budgetID: budgetID, month: month
            )
        }
    }

    private func validatedName(_ name: String, kind: String) -> String? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            errorMessage = "Enter a name for the \(kind.lowercased())."
            return nil
        }
        return trimmed
    }

    private func submit(
        selectedMonth: String?,
        budgetID: String?,
        work: (String, String) async throws -> LoadedBudgetMonth?
    ) async -> BudgetDraftSubmission.Completion? {
        guard !isSubmitting else { return nil }
        guard let selectedMonth, let budgetID else {
            errorMessage = "Open a budget first."
            return nil
        }
        submission = .writing
        errorMessage = nil
        do {
            let loaded = try await work(selectedMonth, budgetID)
            submission = .saved
            return BudgetDraftSubmission.Completion(loaded)
        } catch {
            submission = .ready
            errorMessage = error.userFacingMessage
            return nil
        }
    }
}
