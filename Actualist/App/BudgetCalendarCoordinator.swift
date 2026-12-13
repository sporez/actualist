import Foundation

/// Calendar invalidation is local: closing a month never waits for sync.
@MainActor
final class BudgetCalendarCoordinator: NSObject {
    static let shared = BudgetCalendarCoordinator()

    private weak var appState: AppState?
    private var boundaryTask: Task<Void, Never>?
    private var foregroundRefreshTask: Task<Void, Never>?
    private var generation = OperationGeneration()
    private(set) var currentMonth: String?
    private(set) var currentDay: String?
    private var timeZoneID: String?
    private let now: @MainActor () -> Date
    private let currentTimeZoneID: @MainActor () -> String
    private let publishWidgets: @MainActor () -> Void
    private let reloadCache: @MainActor (AppState, String) async throws -> Void

    /// A new day or time zone changes no table, so its reload is `.wholeBudget`.
    init(now: @escaping @MainActor () -> Date = { Date() },
         currentTimeZoneID: @escaping @MainActor () -> String = { TimeZone.autoupdatingCurrent.identifier },
         publishWidgets: @escaping @MainActor () -> Void = { WidgetSnapshotCoordinator.shared.refresh() },
         reloadCache: @escaping @MainActor (AppState, String) async throws -> Void = { appState, budgetID in
             let store = appState.localFirstStore
             try await store.cacheCoherence.apply(
                 .wholeBudget, database: store.requireDatabase(for: budgetID), budgetID: budgetID
             )
         }) {
        self.reloadCache = reloadCache
        self.now = now
        self.currentTimeZoneID = currentTimeZoneID
        self.publishWidgets = publishWidgets
        super.init()
        for name in [NSNotification.Name.NSCalendarDayChanged, .NSSystemTimeZoneDidChange, .NSSystemClockDidChange] {
            NotificationCenter.default.addObserver(self, selector: #selector(calendarChanged), name: name, object: nil)
        }
    }

    func configure(appState: AppState) {
        self.appState = appState
    }

    @discardableResult
    func beginForeground(forceRefresh: Bool = false) -> Task<Void, Never>? {
        guard boundaryTask == nil else { return foregroundRefreshTask }
        let requested = generation.begin()
        let refreshTask = Task { [weak self] in
            guard let self else { return }
            await self.refresh(force: forceRefresh, generation: requested)
        }
        foregroundRefreshTask = refreshTask
        boundaryTask = Task { [weak self] in
            await refreshTask.value
            while !Task.isCancelled {
                guard let date = self?.now() else { return }
                guard let self else { return }
                let delay = max(
                    1,
                    self.nextLocalDayBoundary(after: date).timeIntervalSince(date)
                )
                do { try await Task.sleep(for: .seconds(delay)) } catch { return }
                guard self.generation.isCurrent(requested, requiringNotCancelled: false) else { return }
                await self.refresh(force: false, generation: requested)
            }
        }
        return refreshTask
    }

    func endForeground() {
        generation.begin()
        boundaryTask?.cancel()
        boundaryTask = nil
        foregroundRefreshTask?.cancel()
        foregroundRefreshTask = nil
    }

    @objc nonisolated private func calendarChanged() {
        Task { @MainActor [weak self] in
            guard let self, self.boundaryTask != nil else { return }
            self.endForeground()
            self.beginForeground(forceRefresh: true)
        }
    }

    func refresh(force: Bool = false) async {
        await refresh(force: force, generation: generation.current)
    }

    private func refresh(force: Bool, generation requested: Int) async {
        guard generation.isCurrent(requested, requiringNotCancelled: true) else { return }
        let date = now()
        let zone = currentTimeZoneID()
        let calendar = localGregorianCalendar(timeZoneID: zone)
        let month = WidgetMonthID.current(now: date, calendar: calendar)
        let day = ActualScheduleRecurrence.dayID(from: date, calendar: calendar)
        guard force || day != currentDay || zone != timeZoneID else { return }
        guard let appState else { return }
        let reloadedBudgetID = appState.settings.selectedBudgetID
        var reloaded = true
        if let reloadedBudgetID, appState.localFirstStore.isOpen(budgetID: reloadedBudgetID) {
            do { try await reloadCache(appState, reloadedBudgetID) } catch { reloaded = false }
        }
        guard generation.isCurrent(requested, requiringNotCancelled: true) else { return }
        // Only a completed reload of the still-selected budget advances the
        // day; otherwise the next refresh retries it.
        if reloaded, appState.settings.selectedBudgetID == reloadedBudgetID {
            currentMonth = month
            currentDay = day
            timeZoneID = zone
        }
        // Also redraw cached summaries if a local read failed. Their typed
        // planned/actual values can select the new headline without SQLite.
        appState.recordLocalDataMutation()
        publishWidgets()
    }

    private func nextLocalDayBoundary(after date: Date) -> Date {
        localGregorianCalendar(timeZoneID: currentTimeZoneID())
            .dateInterval(of: .day, for: date)?.end
            ?? date.addingTimeInterval(6 * 60 * 60)
    }

    private func localGregorianCalendar(timeZoneID: String) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: "en_US_POSIX")
        calendar.timeZone = TimeZone(identifier: timeZoneID) ?? .autoupdatingCurrent
        return calendar
    }
}
