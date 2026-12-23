#if DEBUG && targetEnvironment(simulator)
import Foundation

@MainActor
enum NotificationReviewFixture {
    private static let path = SimulatorLaunchCommand.fromProcessInfo()?.screenPath ?? []
    static let requested = path.starts(with: ["spending", "notification-review"])

    static func clock() -> (() -> ContinuousClock.Instant)? {
        guard requested, path.count == 3, let seconds = Int(path[2]), [29, 30].contains(seconds) else { return nil }
        var instant = ContinuousClock.now
        return {
            defer { instant = instant.advanced(by: .seconds(seconds)) }
            return instant
        }
    }

    static func enabled(in state: AppState) -> Bool {
        requested && state.isDemoMode && state.localFirstStore.isDemoBudgetActive
    }

    static func tap(in state: AppState) async {
        guard enabled(in: state), let budgetID = state.settings.selectedBudgetID,
              let page = state.transactionRepository.cachedTransactions(
                budgetID: budgetID, scope: .spending, query: .all
              ), page.transactions.count > 36 else { return }
        let pending = [16, 36].map { page.transactions[$0] }.compactMap { row -> BackgroundPendingTransactions? in
            guard let id = row.id else { return nil }
            return .init(accountID: row.account, transactionIDs: [id])
        }
        do {
            try await state.localFirstStore.pendingTransactions.registerRemotePendingNewTransactions(
                pending, budgetID: budgetID, notificationID: UUID().uuidString
            )
        } catch {
            assertionFailure("Could not seed the demo notification")
            return
        }
        await state.routeToSpendingFromNotification(budgetID: budgetID)
    }
}
#endif
