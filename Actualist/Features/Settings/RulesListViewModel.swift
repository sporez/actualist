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

    func load(scope: RulesListScope, using appState: AppState) async {
        guard let budgetID = appState.settings.selectedBudgetID else { return }
        changes.readStarting(latest: appState.localFirstStore.cacheCoherence.revisions.latest)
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
            rules = appState.ruleRepository.cachedRules(budgetID: budgetID) ?? rules
            errorMessage = optionsError.flatMap { $0.isCancellation ? nil : $0.userFacingMessage }
        } catch {
            errorMessage = error.userFacingMessage
        }
        isLoading = false
    }

    /// Reloads once for a change newer than the list shows. A change that
    /// lands during the list's own write waits for it: the write reads the
    /// rules back.
    func followChange(_ revision: UInt64?, scope: RulesListScope, using appState: AppState) async {
        guard !isSubmitting, changes.isStale(revision) else { return }
        await load(scope: scope, using: appState)
    }

    func save(ruleID: String?, draft: RuleDraft, using appState: AppState) async -> Bool {
        guard let budgetID = appState.settings.selectedBudgetID else { return false }
        let latestAtStart = appState.localFirstStore.cacheCoherence.revisions.latest
        isSubmitting = true
        defer { isSubmitting = false }
        do {
            if let ruleID {
                try await appState.ruleRepository.updateRuleAndRefresh(
                    budgetID: budgetID,
                    ruleID: ruleID,
                    draft: draft
                )
            } else {
                try await appState.ruleRepository.createRuleAndRefresh(budgetID: budgetID, draft: draft)
            }
            rules = appState.ruleRepository.cachedRules(budgetID: budgetID) ?? rules
            noteOwnWrite(latestAtStart: latestAtStart, using: appState)
            errorMessage = nil
            successFeedback += 1
            return true
        } catch {
            errorMessage = error.userFacingMessage
            return false
        }
    }

    func duplicate(_ rule: ManagedRule, using appState: AppState) async -> Bool {
        guard let draft = rule.draft, !isSubmitting else { return false }
        return await save(ruleID: nil, draft: draft, using: appState)
    }

    func delete(ruleID: String, using appState: AppState) async -> Bool {
        guard let budgetID = appState.settings.selectedBudgetID else { return false }
        let latestAtStart = appState.localFirstStore.cacheCoherence.revisions.latest
        isSubmitting = true
        defer { isSubmitting = false }
        do {
            try await appState.ruleRepository.deleteRuleAndRefresh(budgetID: budgetID, ruleID: ruleID)
            rules = appState.ruleRepository.cachedRules(budgetID: budgetID) ?? rules
            noteOwnWrite(latestAtStart: latestAtStart, using: appState)
            errorMessage = nil
            successFeedback += 1
            return true
        } catch {
            errorMessage = error.userFacingMessage
            return false
        }
    }

    /// The rules just copied were refreshed before the write returned. A
    /// change another source published during the write is read now; the
    /// scope only filters what the list shows.
    private func noteOwnWrite(latestAtStart: UInt64, using appState: AppState) {
        changes.ownWriteReturnedFreshValue(
            latestAtStart: latestAtStart, latest: appState.localFirstStore.cacheCoherence.revisions.latest
        )
        guard changes.isStale(appState.dataRevision(of: Self.followedCaches)) else { return }
        Task { await load(scope: .all, using: appState) }
    }
}
