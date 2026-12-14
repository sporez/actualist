import Foundation
import Observation

@MainActor
@Observable
final class SchedulesViewModel {
    private(set) var context: SchedulesViewContext
    private(set) var loadedIdentity: SchedulesBudgetIdentity?
    private(set) var snapshot: LoadedSchedules?
    private(set) var isLoading = true
    private(set) var isRefreshing = false
    private(set) var errorMessage: String?
    private(set) var autoPostRefusals: [ScheduleAutoPostRefusal] = []
    /// Set when automatic posting committed a post that skipped a rule. Those
    /// posts succeeded, so it is separate from `autoPostRefusals`.
    private(set) var autoPostSkippedRuleNotice: String?
    var searchText = ""
    var showsCompleted = false

    @ObservationIgnored private var loadGeneration = OperationGeneration()
    @ObservationIgnored private var changes = BudgetChangeCursor()

    /// The list and the pushed detail copy the schedules cache.
    static let followedCaches: Set<BudgetCache> = [.schedules]

    init(context: SchedulesViewContext) {
        self.context = context
    }

    var budgetID: String? { loadedIdentity?.budgetID }

    var sections: [ScheduleListSection] {
        let rows = filteredRows
        return ScheduleListSectionKind.allCases.compactMap { kind in
            if kind == .completed && !showsCompleted { return nil }
            let matching = rows.filter { SchedulePresentation.section(for: $0.status) == kind }
            return matching.isEmpty ? nil : ScheduleListSection(kind: kind, rows: matching)
        }
    }

    /// Refused automatic posts that still apply: the schedule exists and its
    /// next date is still the refused occurrence.
    var autoPostRefusalRows: [ScheduleAutoPostRefusalRow] {
        guard let schedules = snapshot?.schedules else { return [] }
        return autoPostRefusals.compactMap { refusal in
            guard let schedule = schedules.first(where: { $0.id == refusal.scheduleID }),
                  schedule.effectiveNextDate == refusal.occurrenceDayID else { return nil }
            return SchedulePresentation.autoPostRefusalRow(
                refusal,
                title: SchedulePresentation.row(schedule, context: context).title
            )
        }
    }

    var completedScheduleCount: Int {
        snapshot?.schedules.count { $0.status == .completed } ?? 0
    }

    var isEmpty: Bool {
        snapshot?.schedules.isEmpty == true && !isLoading
    }

    /// Authoring (the "+" entry) is offered only when the loaded snapshot
    /// confirms this budget's schema supports schedule writes.
    var canAddSchedule: Bool {
        snapshot?.supportsAuthoring == true
    }

    /// Explains the missing "+" once a loaded snapshot proves this budget
    /// cannot support schedule authoring.
    var showsAuthoringUnavailableNotice: Bool {
        snapshot?.supportsAuthoring == false
    }

    var emptyState: ScheduleListEmptyState {
        guard snapshot != nil, !isLoading, sections.isEmpty else { return .none }
        if !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return .noMatches
        }
        if completedScheduleCount > 0 && !showsCompleted {
            return .noActiveSchedules
        }
        return .noSchedules
    }

    func detailPresentation(id: String) -> ScheduleDetailPresentation? {
        guard let snapshot, let detail = snapshot.detail(id: id) else { return nil }
        return SchedulePresentation.detail(
            detail,
            defaultUpcomingLength: snapshot.defaultUpcomingLength,
            context: context
        )
    }

    func scheduleDetail(id: String) -> ScheduleDetail? {
        snapshot?.detail(id: id)
    }

    /// True once a loaded snapshot no longer has the schedule (deleted here or
    /// by sync). A missing snapshot while loading is not a removal.
    func isScheduleRemoved(id: String) -> Bool {
        guard let snapshot, !isLoading else { return false }
        return snapshot.detail(id: id) == nil
    }

    /// Reloads once for a change newer than the list shows.
    func followChange(
        _ revision: UInt64?,
        context: SchedulesViewContext,
        repository: any ScheduleRepositoryProtocol
    ) async {
        guard changes.isStale(revision) else { return }
        await load(context: context, repository: repository, changeRevision: revision)
    }

    /// `changeRevision` is the schedules' published revision when the load
    /// starts; the load covers it.
    func load(
        context: SchedulesViewContext,
        repository: any ScheduleRepositoryProtocol,
        changeRevision: UInt64? = nil
    ) async {
        guard !Task.isCancelled else { return }
        changes.readStarting(latest: changeRevision ?? 0)
        let generation = loadGeneration.begin()
        let previousIdentity = loadedIdentity
        let identityChanged = previousIdentity != context.identity
        let sessionChangedForBudget = previousIdentity?.budgetID == context.identity.budgetID
            && previousIdentity?.sessionGeneration != context.identity.sessionGeneration
        let displayChanged = self.context.currency != context.currency
            || self.context.isPrivacyModeEnabled != context.isPrivacyModeEnabled
        self.context = context
        if identityChanged {
            loadedIdentity = context.identity
            snapshot = nil
            autoPostRefusals = []
            autoPostSkippedRuleNotice = nil
            searchText = ""
            showsCompleted = false
        } else if displayChanged {
            searchText = ""
        }

        let budgetID = context.identity.budgetID
        if !sessionChangedForBudget,
           let cached = repository.cachedSchedules(budgetID: budgetID),
           cached.budgetID == budgetID {
            snapshot = cached
        }
        isLoading = snapshot == nil
        isRefreshing = snapshot != nil
        errorMessage = nil

        do {
            let refreshed = try await repository.refreshSchedules(
                budgetID: budgetID,
                asOf: context.asOfDayID
            )
            try Task.checkCancellation()
            guard loadGeneration.isCurrent(generation, requiringNotCancelled: false),
                  self.context == context,
                  loadedIdentity == context.identity,
                  refreshed.budgetID == budgetID else { return }
            snapshot = refreshed
            autoPostRefusals = repository.scheduleAutoPostRefusals
            autoPostSkippedRuleNotice = repository.hasAutoPostSkippedRuleNotice(budgetID: budgetID)
                ? SkippedRuleNotice.message : nil
            isLoading = false
            isRefreshing = false
        } catch is CancellationError {
            guard loadGeneration.isCurrent(generation, requiringNotCancelled: false) else { return }
            isLoading = false
            isRefreshing = false
        } catch {
            guard loadGeneration.isCurrent(generation, requiringNotCancelled: false),
                  self.context == context,
                  loadedIdentity == context.identity else { return }
            guard !Task.isCancelled else {
                isLoading = false
                isRefreshing = false
                return
            }
            errorMessage = error.userFacingMessage
            isLoading = false
            isRefreshing = false
        }
    }

    func cancelLoad() {
        loadGeneration.begin()
        isLoading = false
        isRefreshing = false
    }

    private var filteredRows: [ScheduleRowPresentation] {
        guard let schedules = snapshot?.schedules else { return [] }
        let rows = schedules.map { SchedulePresentation.row($0, context: context) }
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return rows }
        return rows.filter { $0.searchableText.matchesSearch(query) }
    }
}
