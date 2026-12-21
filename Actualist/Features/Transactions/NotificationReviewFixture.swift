#if DEBUG && targetEnvironment(simulator)
import Foundation

@MainActor
enum NotificationReviewFixture {
    static let requested = SimulatorLaunchCommand.fromProcessInfo()?.screenPath == ["spending", "notification-review"]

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
