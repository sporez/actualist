import SwiftUI
import Observation

struct CategoryMonthDetails: Identifiable, Hashable {
    let category: BudgetMonthCategory
    let month: String
    let modeIdentity: BudgetModeIdentity?
    // Keep the drill-down identity for a later undo, but hide a deleted category's summary.
    fileprivate(set) var isAvailable = true

    init(
        category: BudgetMonthCategory,
        month: String,
        modeIdentity: BudgetModeIdentity? = nil
    ) {
        self.category = category
        self.month = month
        self.modeIdentity = modeIdentity
    }

    var id: String { "\(month)|\(category.id)" }
    var budgetedAmount: Int { category.budgeted }
    var spentAmount: Int { semantics.activityAmount(category.spent) }
    var semantics: BudgetModePresentation { .init(isTracking: modeIdentity?.table == .tracking, isIncome: category.isIncome) }
    var remainingAmount: Int { category.balance }

    var monthTitle: String { ActualDateDisplay.monthYear(month) ?? month }
}

@MainActor
@Observable
final class CategoryMonthDetailsViewModel {
    var details: CategoryMonthDetails
    var isCarryoverEnabled: Bool
    var isUpdatingCarryover = false
    var carryoverErrorMessage: String?
    private(set) var categoryNotePresentation: ActualNotePresentation?
    private(set) var templateDoor: BudgetTemplateDoorRow?
    private(set) var isTrackingBudget = false

    @ObservationIgnored private var detailsRefreshGeneration = OperationGeneration()
    @ObservationIgnored private var carryoverGeneration = OperationGeneration()
    @ObservationIgnored private var noteLoadGeneration = OperationGeneration()
    @ObservationIgnored private var templateDoorGeneration = OperationGeneration()
    @ObservationIgnored private var changes = BudgetChangeCursor()

    /// The month, its notes and the category's templates.
    static let followedCaches: Set<BudgetCache> = [.budgetMonth, .templateBrowser]

    init(details: CategoryMonthDetails) {
        self.details = details
        self.isCarryoverEnabled = details.category.carryover
        self.isTrackingBudget = details.modeIdentity?.table == .tracking
    }

    func refresh(using appState: AppState) async {
        guard !isUpdatingCarryover,
              let budgetID = appState.settings.selectedBudgetID else {
            return
        }
        let repository = appState.budgetRepository

        await refresh(budgetID: budgetID, repository: repository)
        await refreshNote(using: appState)
        await refreshTemplateDoor(using: appState)
    }

    /// Refreshes once for a change newer than the month it shows.
    func followChange(_ revision: UInt64?, using appState: AppState) async {
        guard changes.isStale(revision) else { return }
        await refresh(using: appState)
    }

    func refreshTemplateDoor(using appState: AppState) async {
        guard let budgetID = appState.settings.selectedBudgetID else {
            templateDoor = nil
            return
        }
        await loadTemplateDoor(
            budgetID: budgetID,
            isPrivacyModeEnabled: appState.settings.randomizedDisplayValuesEnabled,
            currency: appState.localFirstStore.budgetCurrency(budgetID: budgetID),
            repository: appState.localFirstStore.templates
        )
    }

    func loadTemplateDoor(
        budgetID: String,
        isPrivacyModeEnabled: Bool,
        currency: BudgetCurrency,
        repository: any BudgetTemplateRepositoryProtocol
    ) async {
        let requestGeneration = templateDoorGeneration.begin()
        if !details.isAvailable || (details.category.isIncome && !isTrackingBudget) {
            templateDoor = nil
            return
        }
        templateDoor = .placeholder(hasDefinition: details.category.hasTemplateDefinition)
        do {
            let snapshot = try await repository.categoryTemplateEditorSnapshot(
                categoryID: details.category.id,
                budgetID: budgetID
            )
            guard templateDoorGeneration.isCurrent(requestGeneration, requiringNotCancelled: false),
                  details.category.id == snapshot.categoryID else {
                return
            }
            templateDoor = .make(
                snapshot: snapshot,
                currency: currency,
                randomized: isPrivacyModeEnabled
            )
        } catch {
            guard templateDoorGeneration.isCurrent(requestGeneration, requiringNotCancelled: false) else {
                return
            }
            templateDoor = .placeholder(hasDefinition: details.category.hasTemplateDefinition)
        }
    }

    func refreshNote(using appState: AppState) async {
        guard let budgetID = appState.settings.selectedBudgetID else {
            categoryNotePresentation = nil
            return
        }
        await loadCategoryNote(
            budgetID: budgetID,
            isPrivacyModeEnabled: appState.settings.randomizedDisplayValuesEnabled,
            repository: appState.localFirstStore.entityNotes
        )
    }

    func loadCategoryNote(
        budgetID: String,
        isPrivacyModeEnabled: Bool,
        repository: any EntityNotesRepositoryProtocol
    ) async {
        let requestGeneration = noteLoadGeneration.begin()
        let categoryID = details.category.id

        guard details.isAvailable, !isPrivacyModeEnabled,
              details.category.hasUserNote,
              let target = ActualNoteTarget.category(
                id: categoryID,
                title: details.category.name
              ) else {
            categoryNotePresentation = nil
            return
        }

        do {
            let note = try await repository.entityNote(target: target, budgetID: budgetID)
            guard noteLoadGeneration.isCurrent(requestGeneration, requiringNotCancelled: false),
                  details.category.id == categoryID else {
                return
            }
            categoryNotePresentation = ActualNotePresentation(userBody: note.displayText)
        } catch {
            guard noteLoadGeneration.isCurrent(requestGeneration, requiringNotCancelled: false) else {
                return
            }
            categoryNotePresentation = nil
        }
    }

    func refresh(
        budgetID: String,
        repository: any BudgetRepositoryProtocol
    ) async {
        let requestGeneration = detailsRefreshGeneration.begin()
        do {
            let loaded = try await repository.budgetMonth(
                budgetID: budgetID,
                selectedMonth: details.month
            )
            guard detailsRefreshGeneration.isCurrent(requestGeneration, requiringNotCancelled: false) else { return }
            apply(loaded)
        } catch {
            // Keep showing the cached summary.
        }
    }

    func setCarryover(_ enabled: Bool, using appState: AppState) async {
        guard let budgetID = appState.settings.selectedBudgetID else {
            return
        }
        let repository = appState.budgetRepository

        await setCarryover(enabled, budgetID: budgetID, repository: repository) {
            guard appState.settings.selectedBudgetID == budgetID else { return nil }
            return appState.dataRevision(of: Self.followedCaches)
        } refreshDetails: {
            await self.refresh(using: appState)
        }
    }

    func setCarryover(
        _ enabled: Bool,
        budgetID: String,
        repository: any BudgetRepositoryProtocol,
        currentRevision: () -> UInt64?,
        refreshDetails: () async -> Void
    ) async {
        await setCarryover(enabled, budgetID: budgetID, repository: repository)
        // A failed write returns no month. A successful one can still predate a later change.
        guard !isUpdatingCarryover, changes.isStale(currentRevision()) else { return }
        await refreshDetails()
    }

    func setCarryover(
        _ enabled: Bool,
        budgetID: String,
        repository: any BudgetRepositoryProtocol
    ) async {
        guard details.isAvailable, !isUpdatingCarryover, enabled != isCarryoverEnabled else {
            return
        }

        let table = details.modeIdentity?.table ?? (isTrackingBudget ? .tracking : .envelope)
        if details.category.isIncome,
           !BudgetActionEligibility.allows(.carryover(isIncome: true), in: table) {
            carryoverErrorMessage = "Rollover is not available for income in tracking budgets."
            return
        }

        let previousValue = isCarryoverEnabled
        let requestGeneration = carryoverGeneration.begin()
        let expectedMode = details.modeIdentity
        isCarryoverEnabled = enabled
        isUpdatingCarryover = true
        defer { isUpdatingCarryover = false }
        carryoverErrorMessage = nil

        do {
            let loaded = try await repository.setCategoryCarryoverAndRefresh(expectedMode: expectedMode,
                categoryID: details.category.id,
                carryover: enabled,
                budgetID: budgetID,
                startMonth: details.month
            ) {}
            guard carryoverGeneration.isCurrent(requestGeneration, requiringNotCancelled: false),
                  details.modeIdentity == expectedMode else { return }
            guard loaded.modeIdentity == expectedMode else {
                isCarryoverEnabled = previousValue
                carryoverErrorMessage = BudgetModeWriteError.budgetChanged.localizedDescription
                return
            }
            apply(loaded)
        } catch {
            guard carryoverGeneration.isCurrent(requestGeneration, requiringNotCancelled: false),
                  details.modeIdentity == expectedMode else {
                return
            }
            isCarryoverEnabled = previousValue
            carryoverErrorMessage = error.userFacingMessage
        }
    }

    private func apply(_ loaded: LoadedBudgetMonth) {
        changes.readStarting(latest: loaded.changeRevision)
        guard let category = loaded.month.categoryGroups
            .flatMap(\.categories)
            .first(where: { $0.id == details.category.id }) else {
            details.isAvailable = false
            noteLoadGeneration.begin()
            templateDoorGeneration.begin()
            categoryNotePresentation = nil
            templateDoor = nil
            return
        }

        details = CategoryMonthDetails(
            category: category,
            month: details.month,
            modeIdentity: loaded.modeIdentity
        )
        isCarryoverEnabled = category.carryover
        isTrackingBudget = loaded.isTrackingBudget
    }
}


enum TransactionFeedScope: Hashable {
    case account(ActualAccount)
    case spending
    case category(CategoryMonthDetails)

    var title: String {
        switch self {
        case .account(let account): account.name
        case .spending: "Spending"
        case .category(let details): details.category.name
        }
    }

    var account: ActualAccount? {
        switch self {
        case .account(let account): account
        case .spending, .category: nil
        }
    }

    var showsSummaryHeader: Bool {
        switch self {
        case .account:
            true
        case .category(let details):
            details.isAvailable
        case .spending:
            false
        }
    }

    var refreshTargetDescription: String {
        switch self {
        case .account: "this account"
        case .spending: "Spending"
        case .category: "this category"
        }
    }

    var categoryDetails: CategoryMonthDetails? {
        guard case .category(let details) = self else { return nil }
        return details
    }

    var prefilledCategoryName: String? {
        guard let categoryDetails, categoryDetails.isAvailable else { return nil }
        return categoryDetails.category.name
    }

    var showsAccountNames: Bool {
        if case .account = self { return false }
        return true
    }

    var queryScope: TransactionQueryScope? {
        switch self {
        case .account(let account): .account(account.id)
        case .spending: .spending
        case .category: nil
        }
    }
}
