import Foundation
import Observation

/// Window-local state for the wide budget presentation.
///
/// The viewport shares its window's assignment workflow with compact Budget. Month values
/// remain `LoadedBudgetMonth` snapshots from that repository; the optional
/// privacy projection is applied only when the view asks for display data.
@MainActor
@Observable
final class BudgetViewportModel {
    struct SelectedCell: Hashable, Sendable {
        let categoryID: String
        let month: String
    }

    let repository: any BudgetRepositoryProtocol
    let assignmentWorkflow: BudgetAssignmentWorkflow
    private let expansionStore: (any BudgetGroupExpansionStore)?
    private let now: () -> Date

    private(set) var budgetID: String?
    private(set) var anchorMonth: String?
    private(set) var monthSnapshots: [String: LoadedBudgetMonth] = [:]
    private(set) var isLoading = false
    private(set) var errorMessage: String?
    private(set) var monthErrors: [String: String] = [:]
    @ObservationIgnored private var generation = OperationGeneration()
    @ObservationIgnored private var budgetGeneration = OperationGeneration()
    /// The full re-read a reactivation started for the newest change it missed.
    @ObservationIgnored private var catchUp: (revision: UInt64, task: Task<Void, Never>)?
    /// The newest change skipped while an assignment was being saved.
    @ObservationIgnored private var skippedChange: UInt64?
    private var hardwareInputText = ""
    private var expansionInitializedBudgetID: String?

    var resolvedMonthCount: Int = 1
    var showHidden = false
    var expandedGroupIDs: Set<String> = []
    var selectedCell: SelectedCell? {
        assignmentWorkflow.context.map { SelectedCell(categoryID: $0.categoryID, month: $0.month) }
    }
    /// Keep the editor anchored to a retained row when resizing removes its
    /// month. The assignment context still owns the original destination.
    var assignmentPresentationCell: SelectedCell? {
        guard let selectedCell, let firstMonth = visibleMonths.first else { return nil }
        return visibleMonths.contains(selectedCell.month)
            ? selectedCell
            : SelectedCell(categoryID: selectedCell.categoryID, month: firstMonth)
    }

    /// Which layout owns the assignment presentation. The session changes it
    /// before the previous host tears down.
    var assignmentHost: AdaptiveRootPresentationMode = .sidebar
    private(set) var inspectedCell: SelectedCell?
    var selectedCategoryMonth: String? { inspectedCell?.month }

    func assignmentAmountDisplay(randomized: Bool) -> BudgetAssignedAmountDisplay? {
        guard let selectedCell, let category = category(at: selectedCell),
              let currency = currencyForSelectedCell else { return nil }
        let displayCategory = randomized ? BudgetMonthPrivacyProjection.project(category: category,
            month: selectedCell.month, currency: currency, table: isTrackingBudget ? .tracking : .envelope) : category
        return assignmentWorkflow.amountDisplay(for: displayCategory, currency: currency, randomized: randomized)
    }

    var assignmentHasTemplate: Bool {
        guard let selectedCell else { return false }
        return BudgetTemplateActionAvailability.hasCategoryAction(
            for: selectedCell.categoryID,
            in: monthSnapshots[selectedCell.month]?.month.categoryGroups ?? []
        )
    }

    var selectedCategoryDetails: CategoryMonthDetails? {
        guard let inspectedCell,
              let category = category(at: inspectedCell) else {
            return nil
        }
        return CategoryMonthDetails(
            category: category,
            month: inspectedCell.month,
            modeIdentity: monthSnapshots[inspectedCell.month]?.modeIdentity
        )
    }

    init(
        repository: any BudgetRepositoryProtocol, assignmentWorkflow: BudgetAssignmentWorkflow? = nil,
        expansionStore: (any BudgetGroupExpansionStore)? = nil, now: @escaping () -> Date = Date.init
    ) {
        self.repository = repository
        self.assignmentWorkflow = assignmentWorkflow ?? BudgetAssignmentWorkflow()
        self.expansionStore = expansionStore
        self.now = now
    }

    var visibleMonths: [String] {
        guard let anchorMonth else { return [] }
        return (0..<max(1, min(resolvedMonthCount, 5))).map {
            Self.monthID(anchorMonth, offsetBy: $0)
        }
    }

    var visibleSnapshots: [LoadedBudgetMonth] {
        visibleMonths.compactMap { monthSnapshots[$0] }
    }

    var isTrackingBudget: Bool {
        visibleSnapshots.first?.isTrackingBudget == true
    }

    var modeIdentity: BudgetModeIdentity? {
        visibleSnapshots.first?.modeIdentity
    }

    func snapshot(for month: String) -> LoadedBudgetMonth? { monthSnapshots[month] }

    func setResolvedMonthCount(_ count: Int) {
        resolvedMonthCount = max(1, min(count, 5))
        trimCache()
    }

    /// Hydrates the workspace for the budget the session has already adopted.
    /// The grid leaves the view tree while another sidebar item shows, so it
    /// also catches up to the store's month revision on reactivation.
    func activate(
        budgetID: String,
        monthCount: Int,
        changeRevision: UInt64? = nil
    ) async {
        guard !Task.isCancelled, self.budgetID == budgetID else { return }
        let activeBudget = budgetGeneration.current
        setResolvedMonthCount(monthCount)
        if let changeRevision, showsOlderData(than: changeRevision) {
            // Changes landed while hidden: read every column once. The view
            // can activate again while its layout settles; that joins the
            // read already running for the same change.
            if let catchUp, catchUp.revision >= changeRevision {
                await catchUp.task.value
            } else {
                let task = Task {
                    guard self.budgetGeneration.isCurrent(activeBudget, requiringNotCancelled: true) else { return }
                    _ = await self.refreshVisibleMonths()
                }
                catchUp = (changeRevision, task)
                await task.value
            }
            guard budgetGeneration.isCurrent(activeBudget, requiringNotCancelled: false) else { return }
            if catchUp?.revision == changeRevision { catchUp = nil }
        }
        // A wider layout may retain columns the initial frame or catch-up did not read.
        guard !Task.isCancelled, self.budgetID == budgetID else { return }
        _ = await refreshVisibleMonths(preservingLoadedMonths: true)
    }

    /// Drop retained columns before a replacement read can fail, even when its ID is unchanged.
    func resetForOpening() {
        guard budgetID != nil else { return }
        generation.begin()
        budgetGeneration.begin()
        catchUp?.task.cancel()
        catchUp = nil
        skippedChange = nil
        budgetID = nil
        anchorMonth = nil
        monthSnapshots = [:]
        expandedGroupIDs = []
        inspectedCell = nil
        expansionInitializedBudgetID = nil
        hardwareInputText = ""
        isLoading = false
        errorMessage = nil
        monthErrors = [:]
    }

    func load(
        budgetID: String,
        anchorMonth: String? = nil,
        preservingAssignment: Bool = false,
        seeds: [String: LoadedBudgetMonth] = [:]
    ) async {
        if !preservingAssignment, self.anchorMonth != anchorMonth {
            assignmentWorkflow.invalidate()
        }
        assignmentWorkflow.reconcile(budgetID: budgetID)
        if self.budgetID != budgetID { resetForOpening() }
        let requestGeneration = generation.begin()
        self.budgetID = budgetID
        self.anchorMonth = anchorMonth
        errorMessage = nil
        monthErrors = [:]
        isLoading = true

        do {
            let first: LoadedBudgetMonth
            if let anchorMonth, let seeded = seeds[anchorMonth] {
                first = seeded
            } else if let anchorMonth {
                first = try await repository.budgetMonth(
                    budgetID: budgetID,
                    selectedMonth: anchorMonth
                )
            } else {
                first = try await repository.currentBudgetMonth(
                    budgetID: budgetID,
                    preferredMonth: YearMonth(date: now()).rawValue
                )
            }
            try Task.checkCancellation()
            guard generation.isCurrent(requestGeneration, requiringNotCancelled: false), self.budgetID == budgetID else { return }
            self.anchorMonth = first.month.month
            try await loadVisibleMonths(
                generation: requestGeneration,
                seeds: seeds.merging([first.month.month: first]) { _, replacement in replacement }
            )
        } catch where error.isCancellation {
            if generation.isCurrent(requestGeneration, requiringNotCancelled: false) { isLoading = false }
            return
        } catch {
            guard generation.isCurrent(requestGeneration, requiringNotCancelled: false) else { return }
            errorMessage = error.userFacingMessage
        }
        if generation.isCurrent(requestGeneration, requiringNotCancelled: false) { isLoading = false }
    }

    func moveAnchor(by offset: Int) async {
        guard let anchorMonth, let budgetID else { return }
        await load(budgetID: budgetID, anchorMonth: Self.monthID(anchorMonth, offsetBy: offset))
    }

    /// The Today button would do nothing while the first column is already the
    /// current month, so it shows only when the anchor is elsewhere.
    var showsJumpToCurrentMonth: Bool {
        guard let anchorMonth else { return false }
        return anchorMonth != YearMonth(date: now()).rawValue
    }

    func jumpToCurrentMonth() async {
        guard let budgetID else { return }
        await load(budgetID: budgetID, anchorMonth: YearMonth(date: now()).rawValue)
    }

    func selectCategory(categoryID: String, month: String) {
        let cell = SelectedCell(categoryID: categoryID, month: month)
        inspectedCell = category(at: cell) == nil ? nil : cell
    }

    func toggleGroup(id: String) {
        let isExpanded = !expandedGroupIDs.contains(id)
        if isExpanded { expandedGroupIDs.insert(id) } else { expandedGroupIDs.remove(id) }
        guard let budgetID, let groups = visibleSnapshots.first?.month.categoryGroups else { return }
        expansionStore?.recordGroupExpansion(isExpanded, groupID: id, budgetID: budgetID, groups: groups)
    }

    func closeInspector() {
        inspectedCell = nil
    }

    func setShowHidden(_ value: Bool) {
        showHidden = value
        normalizeState(using: visibleSnapshots.first?.month)
    }

    /// Adopts the compact model's month as the workspace anchor. `seed` is the
    /// restored `LoadedBudgetMonth` the first frame already consumed; when it
    /// matches the anchor the workspace presents it instead of re-reading the
    /// same month, and only the supplementary columns hydrate afterwards.
    func adoptCompactState(
        _ compactModel: BudgetViewModel,
        budgetID: String,
        seed: LoadedBudgetMonth? = nil
    ) async {
        let belongsToBudget = compactModel.loadedBudgetID == budgetID
        let month = belongsToBudget
            ? (compactModel.selectedMonth ?? compactModel.budgetMonth?.month)
            : nil
        let expansion = belongsToBudget ? compactModel.expandedGroupIDs : nil
        let anchor = assignmentWorkflow.isPresented && self.budgetID == budgetID ? anchorMonth : month
        var seeds: [String: LoadedBudgetMonth] = [:]
        if let seed, let anchor, seed.month.month == anchor, seed.selectedMonth == anchor {
            seeds[anchor] = seed
        }
        await load(budgetID: budgetID, anchorMonth: anchor, preservingAssignment: true, seeds: seeds)
        if let expansion {
            let validIDs = Set(visibleSnapshots.first?.month.categoryGroups.filter { !$0.isIncome || isTrackingBudget }.map(\.id) ?? [])
            expandedGroupIDs = expansion.intersection(validIDs)
        }
        synchronizeHardwareBuffer()
    }

    func prepareCompactState(_ compactModel: BudgetViewModel) async {
        guard let budgetID, let anchorMonth else { return }
        closeInspector()
        let editingMonth = assignmentWorkflow.context?.month ?? anchorMonth
        await compactModel.selectMonth(editingMonth, budgetID: budgetID, repository: repository)
        compactModel.expandedGroupIDs = expandedGroupIDs
    }

    func beginAssignmentEditing(categoryID: String, month: String) {
        let cell = SelectedCell(categoryID: categoryID, month: month)
        guard !assignmentWorkflow.isSubmitting, visibleMonths.contains(month),
              let category = category(at: cell), (!category.isIncome || monthSnapshots[month]?.isTrackingBudget == true) else { return }
        assignmentWorkflow.begin(
            for: category,
            budgetID: budgetID,
            month: month,
            modeIdentity: monthSnapshots[month]?.modeIdentity,
            currency: monthSnapshots[month]?.currency ?? .usd
        )
        hardwareInputText = ""
    }

    /// Handles one hardware-keyboard token. Return/Tab submit through the
    /// shared assignment workflow; this method never performs money math.
    @discardableResult
    func handleHardwareInput(_ input: String) async -> Bool {
        guard assignmentWorkflow.isPresented, !assignmentWorkflow.isSubmitting,
              let action = BudgetAssignmentHardwareInput.action(for: input) else { return false }
        switch action {
        case .digit(let digit):
            return replaceHardwareInput(hardwareInputText + String(digit))
        case .decimalPoint:
            guard currencyForSelectedCell?.displayDecimalPlaces != 0,
                  !hardwareInputText.contains(".") else { return false }
            return replaceHardwareInput(hardwareInputText.isEmpty ? "0." : hardwareInputText + ".")
        case .addition, .subtraction:
            assignmentWorkflow.setInputMode(action == .addition ? .addition : .subtraction)
            hardwareInputText = ""
            assignmentWorkflow.replaceInputDigits("")
            return true
        case .commit:
            return await submitAssignment()
        case .cancel:
            cancelAssignmentEditing()
            hardwareInputText = ""
            return true
        case .delete:
            guard !hardwareInputText.isEmpty else { return false }
            return replaceHardwareInput(String(hardwareInputText.dropLast()))
        case .next:
            return await traverseAssignment(backward: false)
        case .previous:
            return await traverseAssignment(backward: true)
        }
    }

    @discardableResult
    func traverseAssignment(backward: Bool) async -> Bool {
        guard let selectedCell else { return false }
        let context = budgetGeneration.current
        let cells = editableCells()
        guard let index = cells.firstIndex(of: selectedCell), cells.count > 1 else { return false }
        let nextIndex = (index + (backward ? -1 : 1) + cells.count) % cells.count
        if assignmentWorkflow.draft?.inputDigits.isEmpty == false {
            guard await submitAssignment() else { return false }
        } else {
            assignmentWorkflow.cancel()
        }
        guard budgetGeneration.isCurrent(context, requiringNotCancelled: false) else { return false }
        beginAssignmentEditing(categoryID: cells[nextIndex].categoryID, month: cells[nextIndex].month)
        return true
    }

    func submitAssignment() async -> Bool {
        guard let budgetID, let selectedCell,
              !assignmentWorkflow.isSubmitting else { return false }
        let context = budgetGeneration.current
        guard await assignmentWorkflow.submit(
                  selectedMonth: selectedCell.month,
                  budgetID: budgetID,
                  repository: repository
              ) != nil else {
            // Nothing is read back; the draft keeps its input and its error.
            await followChange(skippedChange)
            return false
        }
        guard budgetGeneration.isCurrent(context, requiringNotCancelled: false) else { return false }
        hardwareInputText = ""
        // Publish all displayed months together, including balances carried
        // forward by the assignment, without changing the navigation anchor.
        _ = await refreshVisibleMonths()
        return true
    }

    /// A popover reports dismissal both for a user tap outside and when its
    /// host is torn down by a resize. Only the wide grid's own presentation may
    /// cancel; once the compact host owns the draft, teardown hands it off.
    func assignmentPopoverDismissed(categoryID: String, month: String) {
        guard assignmentHost == .sidebar,
              assignmentPresentationCell == SelectedCell(categoryID: categoryID, month: month) else { return }
        cancelAssignmentEditing()
    }

    func cancelAssignmentEditing() {
        assignmentWorkflow.cancel()
        if !assignmentWorkflow.isPresented {
            hardwareInputText = ""
        }
    }

    func appendKeypadDigit(_ digit: Int) {
        assignmentWorkflow.appendDigit(digit)
        synchronizeHardwareBuffer()
    }

    func deleteKeypadDigit() {
        assignmentWorkflow.deleteDigit()
        synchronizeHardwareBuffer()
    }

    func clearKeypadInput() {
        assignmentWorkflow.clearInputOrCancel()
        synchronizeHardwareBuffer()
    }

    func setAssignmentInputMode(_ mode: BudgetAssignmentInputMode) {
        assignmentWorkflow.setInputMode(mode)
    }

    func showAssignmentDetails() {
        guard let selectedCell else { return }
        selectCategory(categoryID: selectedCell.categoryID, month: selectedCell.month)
        cancelAssignmentEditing()
    }

    private var currencyForSelectedCell: BudgetCurrency? {
        guard let selectedCell else { return nil }
        return monthSnapshots[selectedCell.month]?.currency
    }

    private func replaceHardwareInput(_ text: String) -> Bool {
        if text.isEmpty {
            hardwareInputText = ""
            assignmentWorkflow.replaceInputDigits("")
            return true
        }
        guard assignmentWorkflow.isPresented,
              let currency = currencyForSelectedCell,
              let digits = BudgetAssignmentHardwareInput.minorDigits(
                  for: text,
                  currency: currency
              ) else { return false }
        assignmentWorkflow.replaceInputDigits(digits)
        hardwareInputText = text
        return true
    }

    private func synchronizeHardwareBuffer() {
        guard let digits = assignmentWorkflow.draft?.inputDigits, !digits.isEmpty,
              let currency = currencyForSelectedCell else {
            hardwareInputText = ""
            return
        }
        let padded = String(repeating: "0", count: max(0, currency.displayDecimalPlaces + 1 - digits.count)) + digits
        if currency.displayDecimalPlaces == 0 { hardwareInputText = padded }
        else {
            let split = padded.index(padded.endIndex, offsetBy: -currency.displayDecimalPlaces)
            hardwareInputText = String(padded[..<split]) + "." + padded[split...]
        }
    }

    private func editableCells() -> [SelectedCell] {
        visibleMonths.flatMap { month -> [SelectedCell] in
            guard let snapshot = monthSnapshots[month] else { return [] }
            return snapshot.month.categoryGroups
                .filter { (!$0.isIncome || snapshot.isTrackingBudget) && expandedGroupIDs.contains($0.id) }
                .flatMap { group in
                    BudgetCategoryVisibility.displayedCategories(in: group, showHidden: showHidden)
                        .map { SelectedCell(categoryID: $0.id, month: month) }
                }
        }
    }

    /// Re-reads every column when a change at `changeRevision` is newer than
    /// one of them. A column the grid's own refresh already read covers it,
    /// and an assignment being saved re-reads every column when it returns, or
    /// follows the skipped change when it fails.
    func followChange(_ changeRevision: UInt64?) async {
        guard !assignmentWorkflow.isSubmitting else {
            skippedChange = changeRevision ?? skippedChange
            return
        }
        guard showsOlderData(than: changeRevision) else { return }
        _ = await refreshVisibleMonths()
    }

    /// Whether a retained column was read before the change at `revision`
    /// was published (`LoadedBudgetMonth.changeRevision`).
    private func showsOlderData(than revision: UInt64?) -> Bool {
        guard let revision else { return false }
        return retainedMonths.contains { monthSnapshots[$0].map { $0.changeRevision < revision } ?? false }
    }

    /// Re-reads the visible months from the repository. `preservingLoadedMonths`
    /// keeps months that already have a snapshot and reads only the rest: the
    /// launch path where the restored anchor month is already presented and the
    /// supplementary columns still have to hydrate.
    @discardableResult
    func refreshVisibleMonths(preservingLoadedMonths: Bool = false) async -> Bool {
        guard let budgetID else { return false }
        if anchorMonth == nil {
            await load(budgetID: budgetID)
            return self.budgetID == budgetID && !Task.isCancelled && errorMessage == nil
                && !visibleSnapshots.isEmpty && visibleMonths.allSatisfy { monthErrors[$0] == nil }
        }
        let months = preservingLoadedMonths
            ? retainedMonths.filter { monthSnapshots[$0] == nil }
            : retainedMonths
        guard !months.isEmpty else { return true }
        let requestGeneration = generation.begin()
        isLoading = true
        errorMessage = nil
        defer { if generation.isCurrent(requestGeneration, requiringNotCancelled: false) { isLoading = false } }
        do {
            try await loadVisibleMonths(
                generation: requestGeneration,
                budgetID: budgetID,
                months: months,
                seeds: preservingLoadedMonths ? monthSnapshots : [:]
            )
        } catch where error.isCancellation {
            if generation.isCurrent(requestGeneration, requiringNotCancelled: false) { isLoading = false }
            return false
        } catch {
            if generation.isCurrent(requestGeneration, requiringNotCancelled: false) { errorMessage = error.userFacingMessage }
            return false
        }
        guard generation.isCurrent(requestGeneration, requiringNotCancelled: false) else { return false }
        return visibleMonths.allSatisfy { monthErrors[$0] == nil }
    }

    private func loadVisibleMonths(
        generation requestGeneration: Int,
        budgetID: String? = nil,
        months requestedMonths: [String]? = nil,
        seeds: [String: LoadedBudgetMonth] = [:]
    ) async throws {
        let id = budgetID ?? self.budgetID ?? ""
        var staged: [String: LoadedBudgetMonth] = [:]
        var stagedErrors: [String: String] = [:]
        let months = requestedMonths ?? retainedMonths
        // Each read selects its month for the opening, so the last one read is
        // the selection Templates and Shortcuts use. It must be the first
        // visible column (`AdaptiveBudgetSession.viewedMonth`): read it last,
        // and read a seeded one again when any other column is read.
        let firstColumn = visibleMonths.first
        var order = months.filter { $0 != firstColumn }
        let readsOtherColumns = order.contains { seeds[$0] == nil }
        if let firstColumn, readsOtherColumns || months.contains(firstColumn) { order.append(firstColumn) }
        var latestIdentity: BudgetModeIdentity?
        for month in order {
            try Task.checkCancellation()
            do {
                let loaded: LoadedBudgetMonth
                if let seeded = seeds[month], month != firstColumn || !readsOtherColumns {
                    loaded = seeded
                } else {
                    loaded = try await repository.budgetMonth(budgetID: id, selectedMonth: month)
                }
                staged[month] = loaded
                latestIdentity = loaded.modeIdentity
                stagedErrors.removeValue(forKey: month)
            } catch where error.isCancellation {
                throw CancellationError()
            } catch {
                stagedErrors[month] = error.userFacingMessage ?? UserFacingErrorText.genericFailure
            }
            guard generation.isCurrent(requestGeneration, requiringNotCancelled: false), self.budgetID == id else { return }
        }
        guard generation.isCurrent(requestGeneration, requiringNotCancelled: false), self.budgetID == id else { return }
        let currentIdentity = try await repository.budgetModeIdentity(budgetID: id) ?? latestIdentity
        guard generation.isCurrent(requestGeneration, requiringNotCancelled: false), self.budgetID == id else { return }
        let staleMonths = Set(monthSnapshots.keys.filter { monthSnapshots[$0]?.modeIdentity != currentIdentity })
            .union(staged.keys.filter { staged[$0]?.modeIdentity != currentIdentity })
        if !staleMonths.isEmpty {
            assignmentWorkflow.invalidate()
            inspectedCell = nil
            expansionInitializedBudgetID = nil
        }
        // A failed month may retain its prior data only in the same conversion.
        monthSnapshots = monthSnapshots.filter { $0.value.modeIdentity == currentIdentity }
        staged = staged.filter { $0.value.modeIdentity == currentIdentity }
        for month in staleMonths where staged[month] == nil {
            stagedErrors[month] = stagedErrors[month] ?? "This budget changed. Refresh to see the latest."
        }
        monthSnapshots.merge(staged) { _, replacement in replacement }
        for month in staged.keys { monthErrors.removeValue(forKey: month) }
        monthErrors.merge(stagedErrors) { _, replacement in replacement }
        normalizeState(using: visibleMonths.compactMap { staged[$0]?.month }.first)
        trimCache()
    }

    private func normalizeState(using month: BudgetMonth?) {
        guard let month else { return }
        let groups = Set(month.categoryGroups.filter { !$0.isIncome || isTrackingBudget }.map(\.id))
        if expansionInitializedBudgetID == budgetID {
            expandedGroupIDs.formIntersection(groups)
        } else {
            let expansion = budgetID.flatMap { expansionStore?.groupExpansion(budgetID: $0) } ?? BudgetGroupExpansion()
            expandedGroupIDs = expansion.expandedIDs(in: month.categoryGroups, isTrackingBudget: isTrackingBudget)
            expansionInitializedBudgetID = budgetID
        }
        if let selectedCell, category(at: selectedCell) == nil {
            assignmentWorkflow.invalidate()
            hardwareInputText = ""
        }
        if let inspectedCell, category(at: inspectedCell) == nil {
            self.inspectedCell = nil
        }
    }

    private func category(at cell: SelectedCell) -> BudgetMonthCategory? {
        monthSnapshots[cell.month]?.month.categoryGroups.lazy
            .flatMap { BudgetCategoryVisibility.displayedCategories(in: $0, showHidden: self.showHidden) }
            .first { $0.id == cell.categoryID }
    }

    private var retainedMonths: [String] {
        var keep = Set(visibleMonths)
        if let selectedCell { keep.insert(selectedCell.month) }
        if let selectedCategoryMonth { keep.insert(selectedCategoryMonth) }
        return keep.sorted()
    }

    private func trimCache() {
        let keep = Set(retainedMonths)
        monthSnapshots = monthSnapshots.filter { keep.contains($0.key) }
        monthErrors = monthErrors.filter { keep.contains($0.key) }
    }

    static func monthID(_ month: String, offsetBy offset: Int) -> String {
        YearMonth.shiftedID(month, by: offset, ignoringNonNumericParts: true)
    }
}
