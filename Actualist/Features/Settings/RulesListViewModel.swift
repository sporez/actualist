import Foundation
import Observation

enum RulesListScope: Equatable, Sendable {
    case all
    case payee(String)
}

struct RulesListSection: Equatable, Identifiable {
    let stage: RuleStage
    let rules: [ManagedRule]

    var id: String { stage.rawValue }
}

@MainActor
@Observable
final class RulesListViewModel {
    var rules: [ManagedRule] = []
    var options: RuleEditorOptions?
    var searchText = ""
    var isLoading = false
    var isSubmitting = false
    var errorMessage: String?
    /// Incremented once per saved, duplicated or deleted rule; never on failure.
    private(set) var successFeedback = 0
    @ObservationIgnored private var changes = BudgetChangeCursor()

    /// The list copies the rules cache; a change to it reloads the list.
    static let followedCaches: Set<BudgetCache> = [.rules]

    func displayedRules(for scope: RulesListScope) -> [ManagedRule] {
        let scoped = rules.filter { rule in
            guard !rule.isCompletedScheduleRule else { return false }
            if case .payee(let payeeID) = scope {
                return rule.payeeIDs.contains(payeeID)
            }
            return true
        }
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return scoped }
        return scoped.filter { rule in
            rule.summary(options: options)
                .localizedCaseInsensitiveContains(query)
        }
    }

    func sections(for scope: RulesListScope) -> [RulesListSection] {
        let displayed = displayedRules(for: scope)
        return RuleStage.allCases.compactMap { stage in
            let matches = displayed.filter { ($0.draft?.stage ?? .normal) == stage }
            return matches.isEmpty ? nil : RulesListSection(stage: stage, rules: matches)
        }
    }

    /// `keepingError` leaves the error of a write that just failed on screen.
    func load(scope: RulesListScope, using appState: AppState, keepingError: Bool = false) async {
        guard let budgetID = appState.settings.selectedBudgetID else { return }
        let latestAtStart = appState.localFirstStore.cacheCoherence.revisions.latest
        if let cached = appState.ruleRepository.cachedRules(budgetID: budgetID) {
            rules = cached
        }
        isLoading = rules.isEmpty
        // A failed options read keeps the previous options and is surfaced below.
        var optionsError: Error?
        do {
            options = try await appState.ruleRepository.ruleEditorOptions(budgetID: budgetID)
        } catch {
            optionsError = error
        }
        do {
            try await appState.ruleRepository.refreshRules(budgetID: budgetID)
            if let refreshed = appState.ruleRepository.cachedRules(budgetID: budgetID) {
                rules = refreshed
                changes.readStarting(latest: latestAtStart)
            }
            if !keepingError { errorMessage = optionsError.flatMap { $0.isCancellation ? nil : $0.userFacingMessage } }
        } catch where !keepingError {
            errorMessage = error.userFacingMessage
        } catch {}
        isLoading = false
    }

    /// Reloads once for a change newer than the list shows. A change that
    /// lands during the list's own write waits for it: the write reads the
    /// rules back, and one that fails follows the change itself.
    func followChange(
        _ revision: UInt64?, scope: RulesListScope, using appState: AppState, keepingError: Bool = false
    ) async {
        guard !isSubmitting, changes.isStale(revision) else { return }
        await load(scope: scope, using: appState, keepingError: keepingError)
    }

    func save(ruleID: String?, draft: RuleDraft, using appState: AppState) async -> Bool {
        await submit(using: appState) { repository, budgetID in
            if let ruleID {
                try await repository.updateRuleAndRefresh(budgetID: budgetID, ruleID: ruleID, draft: draft)
            } else {
                try await repository.createRuleAndRefresh(budgetID: budgetID, draft: draft)
            }
        }
    }

    func duplicate(_ rule: ManagedRule, using appState: AppState) async -> Bool {
        guard let draft = rule.draft, !isSubmitting else { return false }
        return await save(ruleID: nil, draft: draft, using: appState)
    }

    func delete(ruleID: String, using appState: AppState) async -> Bool {
        await submit(using: appState) { repository, budgetID in
            try await repository.deleteRuleAndRefresh(budgetID: budgetID, ruleID: ruleID)
        }
    }

    /// Runs one write, then reads a change another source published while it
    /// ran. The scope only filters what the list shows.
    private func submit(
        using appState: AppState,
        _ write: (any RuleRepositoryProtocol, String) async throws -> Void
    ) async -> Bool {
        guard let budgetID = appState.settings.selectedBudgetID else { return false }
        let changeSignal = appState.localFirstStore.cacheCoherence
        let latestAtStart = changeSignal.revisions.latest
        let succeeded: Bool
        isSubmitting = true
        do {
            try await write(appState.ruleRepository, budgetID)
            if let refreshed = appState.ruleRepository.cachedRules(budgetID: budgetID) {
                rules = refreshed
                changes.ownWriteReturnedFreshValue(latestAtStart: latestAtStart, latest: changeSignal.revisions.latest)
            }
            errorMessage = nil
            successFeedback += 1
            succeeded = true
        } catch {
            errorMessage = error.userFacingMessage
            succeeded = false
        }
        isSubmitting = false
        await followChange(
            appState.dataRevision(of: Self.followedCaches), scope: .all, using: appState, keepingError: !succeeded
        )
        return succeeded
    }
}
