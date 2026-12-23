import Foundation

/// Local-first budget reads and writes. Completions run on the main actor so
/// UI refresh hooks can cross this Sendable seam into the store.
protocol BudgetRepositoryProtocol: Sendable {
    func readBudgetMonth(budgetID: String, month: String, allowingFallback: Bool) async throws -> LoadedBudgetMonth
    func currentBudgetMonth(
        budgetID: String,
        preferredMonth: String
    ) async throws -> LoadedBudgetMonth
    func budgetMonth(
        budgetID: String,
        selectedMonth: String
    ) async throws -> LoadedBudgetMonth
    func assignCategoryBudgetAndRefresh(expectedMode: BudgetModeIdentity?,
        categoryID: String,
        budgeted: Int,
        budgetID: String,
        month: String,
        actionSource: BudgetActionSource,
        didAssign: @escaping @MainActor @Sendable () async -> Void
    ) async throws -> LoadedBudgetMonth?
    func setCategoryCarryoverAndRefresh(expectedMode: BudgetModeIdentity?,
        categoryID: String,
        carryover: Bool,
        budgetID: String,
        startMonth: String,
        didSetCarryover: @escaping @MainActor @Sendable () async -> Void
    ) async throws -> LoadedBudgetMonth?
    func setAllExpenseCategoryCarryoverAndRefresh(expectedMode: BudgetModeIdentity?,
        carryover: Bool,
        budgetID: String,
        startMonth: String
    ) async throws -> LoadedBudgetMonth?
    func setCategoryHiddenAndRefresh(
        categoryID: String,
        hidden: Bool,
        budgetID: String,
        month: String,
        didUpdate: @escaping @MainActor @Sendable () async -> Void
    ) async throws -> LoadedBudgetMonth?
    func setCategoryGroupHiddenAndRefresh(
        groupID: String,
        hidden: Bool,
        budgetID: String,
        month: String,
        didUpdate: @escaping @MainActor @Sendable () async -> Void
    ) async throws -> LoadedBudgetMonth?
    func applyBudgetTemplateAndRefresh(expectedMode: BudgetModeIdentity?,
        command: BudgetTemplateCommand,
        budgetID: String,
        month: String,
        didApply: @escaping @MainActor @Sendable () async -> Void
    ) async throws -> LoadedBudgetMonth?
    func applyReviewedBudgetTemplateAndRefresh(
        reviewRevision: BudgetTemplateReviewRevision,
        command: BudgetTemplateCommand,
        budgetID: String,
        month: String,
        didApply: @escaping @MainActor @Sendable () async -> Void
    ) async throws -> LoadedBudgetMonth?
    func moveMoneyAndRefresh(expectedMode: BudgetModeIdentity?,
        commands: [BudgetMoveMoneyCommand],
        budgetID: String,
        month: String,
        actionSource: BudgetActionSource,
        didMove: @escaping @MainActor @Sendable () async -> Void
    ) async throws -> LoadedBudgetMonth?
    func budgetModeIdentity(budgetID: String) async throws -> BudgetModeIdentity?
}

extension BudgetRepositoryProtocol {
    func assignCategoryBudgetAndRefresh(expectedMode: BudgetModeIdentity?,
        categoryID: String,
        budgeted: Int,
        budgetID: String,
        month: String,
        didAssign: @escaping @MainActor @Sendable () async -> Void
    ) async throws -> LoadedBudgetMonth? {
        try await assignCategoryBudgetAndRefresh(expectedMode: expectedMode,
            categoryID: categoryID,
            budgeted: budgeted,
            budgetID: budgetID,
            month: month,
            actionSource: .ui,
            didAssign: didAssign
        )
    }

    func moveMoneyAndRefresh(expectedMode: BudgetModeIdentity?,
        commands: [BudgetMoveMoneyCommand],
        budgetID: String,
        month: String,
        didMove: @escaping @MainActor @Sendable () async -> Void
    ) async throws -> LoadedBudgetMonth? {
        try await moveMoneyAndRefresh(expectedMode: expectedMode,
            commands: commands,
            budgetID: budgetID,
            month: month,
            actionSource: .ui,
            didMove: didMove
        )
    }

    func moveMoneyAndRefresh(expectedMode: BudgetModeIdentity? = nil,
        command: BudgetMoveMoneyCommand,
        budgetID: String,
        month: String,
        actionSource: BudgetActionSource = .ui,
        didMove: @escaping @MainActor @Sendable () async -> Void
    ) async throws -> LoadedBudgetMonth? {
        try await moveMoneyAndRefresh(expectedMode: expectedMode,
            commands: [command],
            budgetID: budgetID,
            month: month,
            actionSource: actionSource,
            didMove: didMove
        )
    }

}

struct LoadedBudgetMonth: Equatable {
    var modeIdentity: BudgetModeIdentity? = nil
    let availableMonths: [String]
    let selectedMonth: String
    let month: BudgetMonth
    let alerts: [BudgetMonthAlert]
    var currency: BudgetCurrency = .usd
    /// Envelope (false, the Actual default) vs tracking (true). Drives the
    /// overspent hidden-category rule: envelope keeps hidden overspent in the
    /// alert and Cover sheet; tracking drops them, matching Actual web.
    var isTrackingBudget: Bool = false
    /// The newest change the store had published when the read began
    /// (`BudgetChangeRevisions.latest`); the month reflects it and every
    /// earlier one. 0 for a month the store did not read, such as the launch
    /// snapshot.
    var changeRevision: UInt64 = 0
}

struct BudgetMoveMoneyCommand: Hashable, Sendable {
    /// Largest accepted single move in minor units. It keeps the per-category
    /// budgeted sums far from `Int` overflow.
    static let maximumAmount = 1_000_000_000_000

    /// How the store treats the amount. A plain move writes it as given. A cover is limited to what
    /// its source has left, and a move from To Budget into a category (`transferAvailable`) to what
    /// To Budget has, floored at zero, as Actual's cover and transfer-available handlers are.
    enum Kind: Hashable, Sendable {
        case move
        case cover
        case transferAvailable
    }

    let fromCategoryID: String?
    let toCategoryID: String?
    let amount: Int
    var kind: Kind = .move

    /// A move between two categories or into To Budget is a plain move. One that takes from To Budget
    /// into a category is a transfer-available, limited to what To Budget has at commit.
    static func move(fromCategoryID: String?, toCategoryID: String?, amount: Int) -> BudgetMoveMoneyCommand {
        BudgetMoveMoneyCommand(
            fromCategoryID: fromCategoryID,
            toCategoryID: toCategoryID,
            amount: amount,
            kind: fromCategoryID == nil && toCategoryID != nil ? .transferAvailable : .move
        )
    }

    /// The command a move may commit when its source (a category, or To Budget when `fromCategoryID`
    /// is nil) has `sourceAvailable` left. A cover with nothing to move is nil. A transfer-available
    /// keeps a zero amount, because Actual still writes the destination's budget row.
    func limited(toSourceAvailable sourceAvailable: Int) -> BudgetMoveMoneyCommand? {
        let limitedAmount: Int
        switch kind {
        case .move:
            return self
        case .cover:
            limitedAmount = min(amount, sourceAvailable)
            guard amount > 0, limitedAmount > 0 else { return nil }
        case .transferAvailable:
            limitedAmount = max(min(amount, sourceAvailable), 0)
        }
        return BudgetMoveMoneyCommand(
            fromCategoryID: fromCategoryID, toCategoryID: toCategoryID, amount: limitedAmount, kind: kind
        )
    }
}

enum BudgetTemplateApplicationMode: String, Codable, Hashable, Sendable {
    case fillEmpty = "fill-empty"
    case overwrite
}

struct BudgetTemplateCommand: Hashable, Sendable {
    let mode: BudgetTemplateApplicationMode
    let categoryIDs: [String]
    /// Categories left out of the run. Their budgets and goals are not
    /// written, and their existing budgets stay spent from To Budget, as with
    /// Actual's `apply-multiple-templates` over the remaining categories.
    var excludedCategoryIDs: Set<String> = []
    /// A month run without a review: a category whose template can't be
    /// applied (a stale note, an unsupported type, a refused check) is left
    /// out and the rest applies, as the reviewed apply would after skipping
    /// its blocked tiles. A category run still refuses.
    var leavesOutBlockedCategories = false

    static let fillEmpty = BudgetTemplateCommand(mode: .fillEmpty, categoryIDs: [])
    static let overwrite = BudgetTemplateCommand(mode: .overwrite, categoryIDs: [])

    static func category(_ categoryID: String) -> BudgetTemplateCommand {
        BudgetTemplateCommand(mode: .overwrite, categoryIDs: [categoryID])
    }

    func leavingOutBlockedCategories() -> BudgetTemplateCommand {
        var command = self
        command.leavesOutBlockedCategories = true
        return command
    }

    func excluding(_ categoryIDs: Set<String>) -> BudgetTemplateCommand {
        var command = self
        command.excludedCategoryIDs = categoryIDs
        return command
    }
}
