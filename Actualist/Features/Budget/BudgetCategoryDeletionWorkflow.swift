import Observation

@MainActor
@Observable
final class BudgetCategoryDeletionWorkflow {
    struct Destination: Identifiable, Equatable, Sendable {
        let id: String
        let name: String
        let groupName: String
        let hidden: Bool
    }

    enum Target: Equatable, Sendable {
        case category(id: String, name: String, isIncome: Bool)
        case group(id: String, name: String, isIncome: Bool)

        var isIncome: Bool {
            switch self {
            case .category(_, _, let isIncome), .group(_, _, let isIncome): isIncome
            }
        }

        var name: String {
            switch self {
            case .category(_, let name, _), .group(_, let name, _): name
            }
        }

        var deleteTitle: String {
            switch self {
            case .category: "Delete Category"
            case .group: "Delete Group"
            }
        }

        var reviewMessage: String {
            let transfer = "Choose another category to take over its transactions and balance."
            switch self {
            case .category:
                let use = isIncome
                    ? "\(name) has transactions or a leftover balance."
                    : "\(name) has transactions."
                return "\(use) \(transfer)"
            case .group:
                let use = isIncome
                    ? "Categories in \(name) have transactions or a leftover balance."
                    : "Categories in \(name) have transactions."
                return "\(use) \(transfer)"
            }
        }
    }

    enum State: Equatable, Sendable {
        case idle
        case checking
        case ready(requiresTransfer: Bool)
        case submitting
    }

    private(set) var state: State = .idle
    private(set) var target: Target?
    private(set) var destinations: [Destination] = []
    private(set) var selectedDestinationID: String?
    private(set) var errorMessage: String?
    @ObservationIgnored private var origin: (budgetID: String, opening: BudgetActionOpening)?
    @ObservationIgnored private var generation = OperationGeneration()

    var isBusy: Bool {
        state == .checking || state == .submitting
    }

    func prepareCategory(
        _ category: BudgetMonthCategory,
        groups: [BudgetMonthCategoryGroup],
        isTrackingBudget: Bool,
        budgetID: String?,
        opening: BudgetActionOpening,
        repository: any BudgetCategoryLifecycleRepositoryProtocol
    ) async {
        let target = Target.category(id: category.id, name: category.name, isIncome: category.isIncome)
        await prepare(
            target: target, excludedCategoryIDs: [category.id], groups: groups,
            isTrackingBudget: isTrackingBudget, budgetID: budgetID, opening: opening
        ) {
            try await repository.categoryNeedsTransfer(categoryID: category.id, budgetID: $0)
        }
    }

    func prepareGroup(
        _ group: BudgetMonthCategoryGroup,
        groups: [BudgetMonthCategoryGroup],
        isTrackingBudget: Bool,
        budgetID: String?,
        opening: BudgetActionOpening,
        repository: any BudgetCategoryLifecycleRepositoryProtocol
    ) async {
        let categoryIDs = group.categories.map(\.id)
        let target = Target.group(id: group.id, name: group.name, isIncome: group.isIncome)
        await prepare(
            target: target, excludedCategoryIDs: Set(categoryIDs), groups: groups,
            isTrackingBudget: isTrackingBudget, budgetID: budgetID, opening: opening
        ) { budgetID in
            for categoryID in categoryIDs {
                if try await repository.categoryNeedsTransfer(categoryID: categoryID, budgetID: budgetID) {
                    return true
                }
            }
            return false
        }
    }

    func selectDestination(_ categoryID: String?) {
        guard categoryID == nil || destinations.contains(where: { $0.id == categoryID }) else { return }
        selectedDestinationID = categoryID
        errorMessage = nil
    }

    func cancel() {
        generation.begin()
        state = .idle
        target = nil
        origin = nil
        destinations = []
        selectedDestinationID = nil
        errorMessage = nil
    }

    func delete(
        selectedMonth: String?,
        budgetID: String?,
        repository: any BudgetCategoryLifecycleRepositoryProtocol
    ) async -> BudgetDraftSubmission.Completion? {
        guard case .ready(let requiresTransfer) = state, let target else { return nil }
        guard let selectedMonth, let budgetID else {
            errorMessage = "Open a budget first."
            return nil
        }
        guard let origin, origin.budgetID == budgetID, origin.opening.isCurrent else {
            errorMessage = "The budget changed. Start the deletion again."
            return nil
        }
        if requiresTransfer, selectedDestinationID == nil {
            errorMessage = "Choose a category to receive its transactions and balance."
            return nil
        }
        let token = generation.begin()
        state = .submitting
        errorMessage = nil
        do {
            let loaded: LoadedBudgetMonth?
            switch target {
            case .category(let id, _, _):
                loaded = try await repository.deleteCategoryAndRefresh(
                    categoryID: id, transferCategoryID: selectedDestinationID,
                    budgetID: budgetID, month: selectedMonth
                )
            case .group(let id, _, _):
                loaded = try await repository.deleteCategoryGroupAndRefresh(
                    groupID: id, transferCategoryID: selectedDestinationID,
                    budgetID: budgetID, month: selectedMonth
                )
            }
            guard generation.isCurrent(token, requiringNotCancelled: false) else { return nil }
            cancel()
            return BudgetDraftSubmission.Completion(loaded)
        } catch {
            guard generation.isCurrent(token, requiringNotCancelled: false) else { return nil }
            state = .ready(requiresTransfer: requiresTransfer)
            errorMessage = error.userFacingMessage
            return nil
        }
    }

    private func prepare(
        target: Target,
        excludedCategoryIDs: Set<String>,
        groups: [BudgetMonthCategoryGroup],
        isTrackingBudget: Bool,
        budgetID: String?,
        opening: BudgetActionOpening,
        needsTransfer: (String) async throws -> Bool
    ) async {
        guard isTrackingBudget || !target.isIncome else {
            cancel()
            errorMessage = "Income categories cannot be changed in this type of budget."
            return
        }
        guard let budgetID else {
            cancel()
            errorMessage = "Open a budget first."
            return
        }
        let token = generation.begin()
        origin = nil
        state = .checking
        self.target = target
        destinations = groups
            .filter { $0.isIncome == target.isIncome }
            .flatMap { group in
                group.categories.compactMap { category in
                    guard category.isIncome == target.isIncome,
                          !excludedCategoryIDs.contains(category.id) else { return nil }
                    return Destination(
                        id: category.id, name: category.name, groupName: group.name,
                        hidden: group.hidden == true || category.hidden == true
                    )
                }
            }
        selectedDestinationID = nil
        errorMessage = nil
        do {
            let required = try await needsTransfer(budgetID)
            guard generation.isCurrent(token, requiringNotCancelled: false) else { return }
            guard opening.isCurrent else { cancel(); return }
            origin = (budgetID, opening)
            state = .ready(requiresTransfer: required)
        } catch {
            guard generation.isCurrent(token, requiringNotCancelled: false) else { return }
            state = .idle
            self.target = nil
            destinations = []
            selectedDestinationID = nil
            errorMessage = error.userFacingMessage
        }
    }
}
