import Foundation

enum AppSyncFailureReason: Equatable, Sendable {
    /// Transport, decoding, or other error with no more specific classification.
    case general
    /// The session is no longer valid; the user must sign in again.
    case authenticationRequired
    /// The server was reachable but refused this copy of the budget
    /// (`BudgetSyncBlock`). The connection itself is healthy.
    case budgetSyncRejected(BudgetSyncBlock)
    /// A Keychain read needed for this operation failed without invalidating the local budget.
    case credentialUnavailable(KeychainReadError)
}

enum AppSyncOperationOutcome: Equatable, Sendable {
    case succeeded
    case alreadyRequested
    case cancelledOrStale
    case failed(message: String, reason: AppSyncFailureReason)
}

extension AppSyncFailureReason {
    /// The connection status a failed refresh should publish. A budget-scoped
    /// rejection means the server answered, so it must not read as offline.
    var connectionStatus: ServerConnectionStatus {
        switch self {
        case .budgetSyncRejected: .syncBlocked
        case .authenticationRequired, .general, .credentialUnavailable: .offline
        }
    }

    var syncBlock: BudgetSyncBlock? {
        if case .budgetSyncRejected(let block) = self { block } else { nil }
    }
}

struct AppSyncRefreshResult: Equatable, Sendable {
    let outcome: AppSyncOperationOutcome
    let shouldPublish: Bool
}

@MainActor
final class AppSyncCoordinator {
    struct RefreshRequest: Equatable, Sendable {
        let budgetID: String
        /// The store session of the budget's open copy (`budgetSessionGeneration`).
        let session: Int
        fileprivate let id: UUID
        fileprivate let sessionID: UUID?
    }

    private struct ActiveRefresh {
        let request: RefreshRequest
        let task: Task<AppSyncOperationOutcome, Never>
    }

    /// One open copy of a budget. Going back to a budget opens a new copy,
    /// which gets its own automatic refresh.
    private struct BudgetSession: Hashable {
        let budgetID: String
        let session: Int
    }

    private var foregroundSessionID: UUID?
    /// The open copies that have had their automatic refresh this foreground session.
    private var automaticRefreshes: Set<BudgetSession> = []
    private var activeRefresh: ActiveRefresh?

    func beginForegroundSession() -> Bool {
        guard foregroundSessionID == nil else {
            return false
        }
        foregroundSessionID = UUID()
        automaticRefreshes = []
        return true
    }

    func endForegroundSession() {
        foregroundSessionID = nil
        automaticRefreshes = []
        cancelRefresh()
    }

    func cancelRefresh() {
        let task = activeRefresh?.task
        activeRefresh = nil
        task?.cancel()
    }

    func isCurrent(_ request: RefreshRequest) -> Bool {
        guard activeRefresh?.request == request else {
            return false
        }
        guard let requestSessionID = request.sessionID else {
            return true
        }
        return foregroundSessionID == requestSessionID
    }

    func refresh(
        budgetID: String,
        serverURLString: String,
        force: Bool,
        store: LocalFirstActualStore,
        onStart: @escaping @MainActor @Sendable () -> Void,
        isBudgetCurrent: @escaping @MainActor @Sendable () -> Bool
    ) async -> AppSyncRefreshResult {
        let session = store.budgetSessionGeneration
        // A refresh of a copy that was closed, even for the same budget opened again, is stale.
        let copyIsCurrent = { @MainActor @Sendable in
            isBudgetCurrent() && store.budgetSessionGeneration == session
        }
        return await refresh(
            budgetID: budgetID,
            session: session,
            force: force,
            onStart: onStart
        ) { [weak self] request in
            guard let self else {
                return .cancelledOrStale
            }
            do {
                // A forced refresh is one the user asked for: it re-reads every loaded cache.
                try await store.refresh(
                    budgetID: budgetID,
                    serverURLString: serverURLString,
                    reloadsEverything: force
                )
                guard self.isCurrent(request), copyIsCurrent() else {
                    return .cancelledOrStale
                }
                return .succeeded
            } catch where error.isCancellation {
                return .cancelledOrStale
            } catch {
                guard copyIsCurrent() else {
                    return .cancelledOrStale
                }
                return .failed(
                    message: error.userFacingMessage ?? UserFacingErrorText.genericFailure,
                    reason: Self.failureReason(for: error)
                )
            }
        }
    }

    /// Classifies a sync/refresh error for the UI's connection status. Typed
    /// domain conditions are the only errors that get a non-`.general` reason;
    /// every other failure keeps the existing offline presentation.
    private static func failureReason(for error: Error) -> AppSyncFailureReason {
        if let error = error as? KeychainReadError { return .credentialUnavailable(error) }
        if (error as? ActualAPIError)?.isAuthenticationFailure == true {
            return .authenticationRequired
        }
        if let block = BudgetSyncBlock(error) {
            return .budgetSyncRejected(block)
        }
        return .general
    }

    func refresh(
        budgetID: String,
        session: Int = 0,
        force: Bool,
        onStart: @escaping @MainActor @Sendable () -> Void = {},
        operation: @escaping @MainActor @Sendable (RefreshRequest) async -> AppSyncOperationOutcome
    ) async -> AppSyncRefreshResult {
        if !force {
            guard foregroundSessionID != nil else {
                return AppSyncRefreshResult(outcome: .cancelledOrStale, shouldPublish: false)
            }
            guard automaticRefreshes.insert(BudgetSession(budgetID: budgetID, session: session)).inserted else {
                return AppSyncRefreshResult(outcome: .alreadyRequested, shouldPublish: false)
            }
        }

        if let activeRefresh, activeRefresh.request.budgetID == budgetID, activeRefresh.request.session == session {
            return AppSyncRefreshResult(
                outcome: await activeRefresh.task.value,
                shouldPublish: false
            )
        }

        if activeRefresh != nil {
            cancelRefresh()
        }

        let request = RefreshRequest(
            budgetID: budgetID,
            session: session,
            id: UUID(),
            sessionID: foregroundSessionID
        )
        onStart()
        let task = Task { @MainActor [weak self] in
            guard let self, !Task.isCancelled else {
                return AppSyncOperationOutcome.cancelledOrStale
            }
            let result = await operation(request)
            guard !Task.isCancelled, self.isCurrent(request) else {
                return .cancelledOrStale
            }
            return result
        }
        activeRefresh = ActiveRefresh(request: request, task: task)

        let result = await task.value
        if activeRefresh?.request == request {
            activeRefresh = nil
        }
        return AppSyncRefreshResult(outcome: result, shouldPublish: true)
    }
}
