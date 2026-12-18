import BackgroundTasks
import Foundation
import UserNotifications

struct PendingBackgroundTaskRequest: Sendable {
    let identifier: String
    let earliestBeginDate: Date?
}

/// The submit, cancel and pending-query surface of `BGTaskScheduler`.
@MainActor
protocol BackgroundTaskScheduling {
    func submit(identifier: String, earliestBeginDate: Date) throws
    func cancel(identifier: String)
    func pendingRequests() async -> [PendingBackgroundTaskRequest]
}

struct SystemBackgroundTaskScheduler: BackgroundTaskScheduling {
    func submit(identifier: String, earliestBeginDate: Date) throws {
        let request = BGAppRefreshTaskRequest(identifier: identifier)
        request.earliestBeginDate = earliestBeginDate
        try BGTaskScheduler.shared.submit(request)
    }

    func cancel(identifier: String) {
        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: identifier)
    }

    func pendingRequests() async -> [PendingBackgroundTaskRequest] {
        await withCheckedContinuation { continuation in
            // Delivered off the main queue, so the closure must not inherit
            // MainActor isolation.
            BGTaskScheduler.shared.getPendingTaskRequests { @Sendable requests in
                continuation.resume(returning: requests.map {
                    PendingBackgroundTaskRequest(identifier: $0.identifier, earliestBeginDate: $0.earliestBeginDate)
                })
            }
        }
    }
}

@MainActor
final class BackgroundTransactionRefreshCoordinator: NSObject, UNUserNotificationCenterDelegate {
    static let shared = BackgroundTransactionRefreshCoordinator()

    static let taskIdentifier = AppInstallationIdentity.current.backgroundTaskIdentifier
    private let requestedInterval: TimeInterval = 60 * 60
    private let scheduler: any BackgroundTaskScheduling
    private let backgroundExecution: any BackgroundExecutionAssertion
    private let now: @MainActor () -> Date
    private var scheduleGeneration = OperationGeneration()
    private weak var appState: AppState?
    private var didRegisterTask = false

    init(
        scheduler: any BackgroundTaskScheduling = SystemBackgroundTaskScheduler(),
        backgroundExecution: any BackgroundExecutionAssertion = UIKitBackgroundExecutionAssertion(),
        now: @escaping @MainActor () -> Date = { Date() }
    ) {
        self.scheduler = scheduler
        self.backgroundExecution = backgroundExecution
        self.now = now
        super.init()
    }

    func configure(appState: AppState) {
        self.appState = appState
        UNUserNotificationCenter.current().delegate = self

        guard !didRegisterTask else {
            return
        }

        didRegisterTask = true
        // This launch closure inherits MainActor; nil would deliver it on a
        // background queue and trap at the Swift 6 isolation check.
        let didRegister = BGTaskScheduler.shared.register(
            forTaskWithIdentifier: Self.taskIdentifier,
            using: .main
        ) { [weak self] task in
            guard let refreshTask = task as? BGAppRefreshTask else {
                task.setTaskCompleted(success: false)
                return
            }
            self?.handle(refreshTask)
        }
        Task { @MainActor in
            appState.updateApplicationBadge()
            appState.recordBackgroundRefreshScheduleAttempt(
                succeeded: didRegister,
                earliestBeginDate: nil,
                message: didRegister ? "Registered background task" : "Failed to register background task"
            )
        }
    }

    /// Triggers repeat on every app switch, so a pending request due within the
    /// interval is kept: replacing it would push its earliest begin date back
    /// each time. The returned task finishes once that decision is made.
    @discardableResult
    func scheduleIfNeeded(for appState: AppState) -> Task<Void, Never>? {
        self.appState = appState
        guard !cancelIfIneligible(appState) else {
            return nil
        }

        let generation = scheduleGeneration.begin()
        return Task {
            let pending = await scheduler.pendingRequests()
            // A cancel or a newer call during the query wins.
            guard scheduleGeneration.isCurrent(generation, requiringNotCancelled: false),
                  !cancelIfIneligible(appState) else {
                return
            }
            let latestKept = now().addingTimeInterval(requestedInterval)
            let isAlreadyScheduled = pending.contains {
                $0.identifier == Self.taskIdentifier
                    && ($0.earliestBeginDate ?? .distantPast) <= latestKept
            }
            if !isAlreadyScheduled {
                submitRequest(for: appState)
            }
        }
    }

    /// The app can be suspended as soon as it reaches the background, so this
    /// holds background execution until the query and any submit finish.
    @discardableResult
    func scheduleOnEnteringBackground(for appState: AppState) -> Task<Void, Never> {
        let assertion = backgroundExecution.begin(name: "Actualist refresh scheduling") {}
        let scheduling = scheduleIfNeeded(for: appState)
        return Task {
            await scheduling?.value
            assertion.end()
        }
    }

    func cancel() {
        scheduleGeneration.begin()
        scheduler.cancel(identifier: Self.taskIdentifier)
    }

    /// Cancels the scheduled task only when neither toggle wants background
    /// work; otherwise (re)schedules, so disabling alerts while background
    /// bank sync is on keeps the task alive.
    func cancelOrReschedule(for appState: AppState) {
        if scheduleSkipReason(for: appState) != nil {
            cancel()
        } else {
            scheduleIfNeeded(for: appState)
        }
    }

    func runBackgroundRefresh() async -> Bool {
        guard let appState else {
            return false
        }
        scheduleNextRun(for: appState)
        return await appState.performBackgroundTransactionRefresh()
    }

    /// The request that launched this run may still be listed as pending, so
    /// the next one is submitted without consulting the pending requests.
    private func scheduleNextRun(for appState: AppState) {
        guard !cancelIfIneligible(appState) else {
            return
        }
        scheduleGeneration.begin()
        submitRequest(for: appState)
    }

    private func cancelIfIneligible(_ appState: AppState) -> Bool {
        guard let skipReason = scheduleSkipReason(for: appState) else {
            return false
        }
        cancel()
        appState.recordBackgroundRefreshScheduleAttempt(
            succeeded: false,
            earliestBeginDate: nil,
            message: skipReason
        )
        return true
    }

    private func submitRequest(for appState: AppState) {
        let earliestBeginDate = now().addingTimeInterval(requestedInterval)

        // A submit replaces the pending request with the same identifier, so
        // nothing is cancelled first and a failed submit keeps that request.
        do {
            try scheduler.submit(identifier: Self.taskIdentifier, earliestBeginDate: earliestBeginDate)
            appState.recordBackgroundRefreshScheduleAttempt(
                succeeded: true,
                earliestBeginDate: earliestBeginDate,
                message: "Scheduled background refresh"
            )
        } catch {
            appState.recordBackgroundRefreshScheduleAttempt(
                succeeded: false,
                earliestBeginDate: earliestBeginDate,
                message: "Schedule failed: \(error.localizedDescription)"
            )
        }
    }

    private func scheduleSkipReason(for appState: AppState) -> String? {
        var reasons: [String] = []
        // One background task serves alerts and bank sync independently.
        if !appState.settings.wantsBackgroundAppRefresh {
            reasons.append("alerts and bank sync disabled")
        }
        if appState.settings.selectedBudgetID == nil {
            reasons.append("no selected budget")
        }
        if appState.credentialAvailability == .absent {
            reasons.append("sync credentials missing")
        }

        guard !reasons.isEmpty else {
            return nil
        }
        return "Skipped schedule: \(reasons.joined(separator: ", "))"
    }

    nonisolated private func handle(_ task: BGAppRefreshTask) {
        BackgroundRefreshTaskDriver.drive(task: task) { [weak self] in
            await self?.runBackgroundRefresh() ?? false
        }
    }

    /// Handles the notification tap through the completion-handler
    /// requirement on purpose. The async spelling cannot be MainActor-
    /// isolated: the SDK's `UNUserNotificationCenter` and
    /// `UNNotificationResponse` are not Sendable, so Swift 6 rejects an
    /// isolated witness. But a `nonisolated` async witness returns on the
    /// cooperative pool, and iOS performs the notification-response
    /// completion (including the background-transition snapshot update)
    /// on that thread — UIKit then aborts with an uncaught
    /// NSAssertionHandler exception in
    /// `_performBlockAfterCATransactionCommitSynchronizes:` when the
    /// notification was tapped while the app was backgrounded. Routing on
    /// the main actor and invoking the completion handler there keeps the
    /// whole response completion on the main thread. Same class of fix as
    /// delivering the BGTask launch handler on `.main`.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let budgetID = response.notification.request.content.userInfo["budgetID"] as? String
        // Invariant: the system block is invoked exactly once, from the main
        // actor, after routing finishes, and is not used anywhere else; the
        // unsafe binding only suspends the Sendable check across that hop.
        nonisolated(unsafe) let completion = completionHandler
        Task { @MainActor in
            await routeNotification(budgetID: budgetID)
            completion()
        }
    }

    private func routeNotification(budgetID: String?) async {
        guard let budgetID, let appState else {
            return
        }
        await appState.routeToSpendingFromNotification(budgetID: budgetID)
    }
}
