import Foundation
@testable import Actualist

actor BudgetViewportTestRepository: BudgetRepositoryProtocol, BudgetHistoryRepositoryProtocol {
    func applyReviewedBudgetTemplateAndRefresh(
        reviewRevision: BudgetTemplateReviewRevision,
        command: BudgetTemplateCommand,
        budgetID: String,
        month: String,
        didApply: @escaping @MainActor @Sendable () async -> Void
    ) async throws -> LoadedBudgetMonth? {
        throw LocalFirstError.unsupportedWrite
    }

    var currentModeIdentity: BudgetModeIdentity?
    var responses: [String: LoadedBudgetMonth] = [:]
    var readErrors: [String: Error] = [:]
    private var blockedMonths: [String: TestLatch] = [:]
    var pendingReads: [String: [CheckedContinuation<Void, Never>]] = [:]
    var assignmentResult: LoadedBudgetMonth?
    var assignmentError: Error?
    var currentReadError: Error?
    var assignmentBlocked = false
    var pendingAssignments: [CheckedContinuation<Void, Never>] = []
    private var assignmentSignals: [CheckedContinuation<Void, Never>] = []
    private var budgetMonthReads: [String: Int] = [:]
    private(set) var currentMonthReads = 0
    /// The month the most recent completed read selected, as the store's shared selection does.
    private(set) var lastSelectedMonth: String?
    private var recentActionsReads = 0
    private var recentActionsHandler: (@Sendable (Int) async -> [BudgetActionRecord])?

    /// Overrides `recentBudgetActions`; the handler receives the 1-based read index.
    func setRecentActionsHandler(_ handler: (@Sendable (Int) async -> [BudgetActionRecord])?) {
        recentActionsHandler = handler
    }

    /// How many times a month was read from the repository. Used to prove the
    /// launch path consumes the restored snapshot instead of reading it again.
    func budgetMonthReadCount(for month: String) -> Int { budgetMonthReads[month, default: 0] }
    func currentBudgetMonthReadCount() -> Int { currentMonthReads }

    func setModeIdentity(_ identity: BudgetModeIdentity?) { currentModeIdentity = identity }
    func budgetModeIdentity(budgetID: String) -> BudgetModeIdentity? { currentModeIdentity }

    func set(_ response: LoadedBudgetMonth) { responses[response.month.month] = response }
    func setError(_ error: Error?, for month: String) {
        if let error { readErrors[month] = error } else { readErrors.removeValue(forKey: month) }
    }
    func setCurrentReadError(_ error: Error?) { currentReadError = error }
    @discardableResult
    func block(_ month: String) -> TestLatch {
        let entered = TestLatch()
        blockedMonths[month] = entered
        return entered
    }
    /// When set, a read returns the response stored when the read began, like
    /// a database read that began before a later commit.
    func setReadsSnapshotAtStart(_ enabled: Bool) { readsSnapshotAtStart = enabled }
    private var readsSnapshotAtStart = false

    func waitUntilReadBlocked(_ month: String) async {
        await blockedMonths[month]?.wait()
    }

    func release(_ month: String) {
        blockedMonths.removeValue(forKey: month)
        let waiters = pendingReads.removeValue(forKey: month) ?? []
        waiters.forEach { $0.resume() }
    }

    func setAssignmentError(_ error: Error?) { assignmentError = error }
    func blockAssignment() { assignmentBlocked = true }
    func waitUntilAssignmentBlocked() async {
        if !pendingAssignments.isEmpty { return }
        await withCheckedContinuation { continuation in assignmentSignals.append(continuation) }
    }
    func releaseAssignment() {
        assignmentBlocked = false
        pendingAssignments.forEach { $0.resume() }
        pendingAssignments.removeAll()
    }

    /// When set, `currentBudgetMonth` answers a month outside it with the last one, as the store does.
    private var availableMonths: [String]?
    func setAvailableMonths(_ months: [String]?) { availableMonths = months }

    func readBudgetMonth(budgetID: String, month: String, allowingFallback: Bool) async throws -> LoadedBudgetMonth {
        if allowingFallback { return try await currentBudgetMonth(budgetID: budgetID, preferredMonth: month) }
        return try await budgetMonth(budgetID: budgetID, selectedMonth: month)
    }

    func currentBudgetMonth(budgetID: String, preferredMonth: String) async throws -> LoadedBudgetMonth {
        currentMonthReads += 1
        if let currentReadError { throw currentReadError }
        let month = availableMonths.map { $0.contains(preferredMonth) ? preferredMonth : $0.last ?? preferredMonth }
        return try await budgetMonth(budgetID: budgetID, selectedMonth: month ?? preferredMonth)
    }

    func budgetMonth(budgetID: String, selectedMonth: String) async throws -> LoadedBudgetMonth {
        budgetMonthReads[selectedMonth, default: 0] += 1
        let startResponse = responses[selectedMonth]
        if let entered = blockedMonths[selectedMonth] {
            entered.trip()
            await withCheckedContinuation { continuation in
                pendingReads[selectedMonth, default: []].append(continuation)
            }
        }
        if let error = readErrors[selectedMonth] { throw error }
        guard let response = readsSnapshotAtStart ? startResponse : responses[selectedMonth] else { throw ViewportTestError.missingMonth(selectedMonth) }
        lastSelectedMonth = selectedMonth
        return response
    }

    func assignCategoryBudgetAndRefresh(expectedMode: BudgetModeIdentity? = nil, categoryID: String, budgeted: Int, budgetID: String, month: String, actionSource: BudgetActionSource, didAssign: @escaping @MainActor @Sendable () async -> Void) async throws -> LoadedBudgetMonth? {
        if assignmentBlocked {
            assignmentSignals.forEach { $0.resume() }
            assignmentSignals.removeAll()
            await withCheckedContinuation { continuation in pendingAssignments.append(continuation) }
        }
        if let assignmentError { throw assignmentError }
        await didAssign()
        let result = assignmentResult ?? BudgetViewportFixtures.loaded(month, categoryID: categoryID, budgeted: budgeted)
        responses[month] = result
        return result
    }

    func setCategoryCarryoverAndRefresh(expectedMode: BudgetModeIdentity? = nil, categoryID: String, carryover: Bool, budgetID: String, startMonth: String, didSetCarryover: @escaping @MainActor @Sendable () async -> Void) async throws -> LoadedBudgetMonth? { throw ViewportTestError.unsupported }
    func setAllExpenseCategoryCarryoverAndRefresh(expectedMode: BudgetModeIdentity? = nil, carryover: Bool, budgetID: String, startMonth: String) async throws -> LoadedBudgetMonth? { throw ViewportTestError.unsupported }
    func setCategoryHiddenAndRefresh(categoryID: String, hidden: Bool, budgetID: String, month: String, didUpdate: @escaping @MainActor @Sendable () async -> Void) async throws -> LoadedBudgetMonth? { throw ViewportTestError.unsupported }
    func setCategoryGroupHiddenAndRefresh(groupID: String, hidden: Bool, budgetID: String, month: String, didUpdate: @escaping @MainActor @Sendable () async -> Void) async throws -> LoadedBudgetMonth? { throw ViewportTestError.unsupported }
    func applyBudgetTemplateAndRefresh(expectedMode: BudgetModeIdentity? = nil, command: BudgetTemplateCommand, budgetID: String, month: String, didApply: @escaping @MainActor @Sendable () async -> Void) async throws -> LoadedBudgetMonth? { throw ViewportTestError.unsupported }
    func moveMoneyAndRefresh(expectedMode: BudgetModeIdentity? = nil, commands: [BudgetMoveMoneyCommand], budgetID: String, month: String, actionSource: BudgetActionSource, didMove: @escaping @MainActor @Sendable () async -> Void) async throws -> LoadedBudgetMonth? { throw ViewportTestError.unsupported }
    func recentBudgetActions(budgetID: String) async throws -> [BudgetActionRecord] {
        recentActionsReads += 1
        guard let recentActionsHandler else { return [] }
        return await recentActionsHandler(recentActionsReads)
    }
    func budgetActionCategoryNames(budgetID: String) async throws -> [String: String] { [:] }
    func budgetActionUndoPreview(actionID: String, budgetID: String) async throws -> BudgetActionUndoPreview { throw ViewportTestError.unsupported }
    func undoBudgetActionAndRefresh(actionID: String, budgetID: String) async throws { throw ViewportTestError.unsupported }
}

enum ViewportTestError: Error { case missingMonth(String); case noAssignmentResult; case unsupported }

enum BudgetViewportFixtures {
    static func loaded(_ month: String, categoryID: String = "groceries", hidden: Bool? = false, groupHidden: Bool? = false, budgeted: Int = 100) -> LoadedBudgetMonth {
        let category = BudgetMonthCategory(id: categoryID, name: categoryID.capitalized, isIncome: false, hidden: hidden, groupID: "group", budgeted: budgeted, spent: 0, balance: budgeted, carryover: true)
        let group = BudgetMonthCategoryGroup(id: "group", name: "Bills", isIncome: false, hidden: groupHidden, budgeted: budgeted, spent: 0, balance: budgeted, categories: [category])
        let budget = BudgetMonth(month: month, incomeAvailable: 0, lastMonthOverspent: 0, forNextMonth: 0, totalBudgeted: budgeted, toBudget: 0, fromLastMonth: 0, totalIncome: 0, totalSpent: 0, totalBalance: budgeted, categoryGroups: [group])
        return LoadedBudgetMonth(availableMonths: [month], selectedMonth: month, month: budget, alerts: [])
    }
}
