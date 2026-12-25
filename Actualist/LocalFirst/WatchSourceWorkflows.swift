import Foundation

struct WatchBudgetSource: Sendable {
    let currency: BudgetCurrency
    let accountIDs: [String]
    let spending: DailySpending
    let entry: WatchEntryOptions?
}

@MainActor
final class WatchSourceWorkflows {
    private unowned let store: LocalFirstActualStore

    init(store: LocalFirstActualStore) {
        self.store = store
    }

    func payee(id: String, budgetID: String) async throws -> ActualPayee? {
        let opening = try BudgetSession.require(store.session, for: budgetID)
        let payee = try await WatchSourceSQL.payee(id: id, in: opening.database)
        guard store.session === opening else { throw CancellationError() }
        return payee
    }

    // The envelope screen omits income groups. Entry validation needs both kinds.
    func category(id: String, budgetID: String) async throws -> ActualCategory? {
        let opening = try BudgetSession.require(store.session, for: budgetID)
        let categories = try await CategorySQL.fetchCategories(in: opening.database)
        guard store.session === opening else { throw CancellationError() }
        return categories.first { $0.id == id }
    }

    func fetch(
        budgetID: String, privacyEnabled: Bool, preferredIDs: [String], defaultID: String?, now: Date
    ) async throws -> WatchBudgetSource {
        let opening = try BudgetSession.require(store.session, for: budgetID)
        let generation = opening.budgetMonth.readGeneration
        let source = try await WatchSourceSQL.fetch(
            now: now, privacyEnabled: privacyEnabled, preferredIDs: preferredIDs, defaultID: defaultID,
            in: opening.database
        )
        guard store.session === opening, opening.budgetMonth.readGeneration == generation else { throw CancellationError() }
        return source
    }
}
