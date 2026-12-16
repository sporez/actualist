import Foundation
import Observation

/// Owns the menu's local eligibility read and a single visible account's run.
/// A stale completion cannot refresh the next account or present its alert.
@MainActor
@Observable
final class AccountBankSyncCoordinator {
    struct Identity: Equatable {
        let budgetID: String?
        let accountID: String
        let generation: Int
        let server: String?
        let linkRevision: Int
    }

    private var identity: Identity?
    private var model: BankSyncViewModel?
    private(set) var message: String?
    var isSyncing: Bool { model?.isSyncing == true }
    var title: String { isSyncing ? "Syncing…" : "Bank Sync Now" }

    func isLinked(_ expected: Identity) -> Bool { identity == expected && model != nil }

    func prepare(_ target: Identity, makeModel: (String) -> BankSyncViewModel) async {
        if identity == target, isSyncing { return }
        identity = target
        model = nil
        message = nil
        guard let budgetID = target.budgetID else { return }
        let candidate = makeModel(budgetID)
        guard await candidate.prepareAccount(target.accountID), !Task.isCancelled, identity == target else { return }
        model = candidate
    }

    func sync(_ expected: Identity, onCompleted: @MainActor () -> Void) async {
        guard isLinked(expected), let model, !isSyncing else { return }
        let result = await model.syncAccount(expected.accountID)
        guard identity == expected, self.model === model, let result else { return }
        message = result
        onCompleted()
    }

    func dismiss() { message = nil }
}
