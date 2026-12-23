import Foundation
import Observation

@MainActor
@Observable
final class WalletImportCoordinator {
    struct Row: Identifiable, Equatable {
        var id: UUID { link.id }
        let link: WalletLink
        let name: String
        let status: String
        let state: ActualBankSyncState
        var needsAttention: Bool { state == .failed }
    }

    enum Phase {
        case idle, authorizing, offeringSettings, awaitingReturn, choosing, saving, unlinking
    }

    private let repository: any WalletImportRepositoryProtocol
    private let generation: Int
    private let server: String?
    private let suggestions: [String: String]
    let budgetID: String
    let budgetName: String
    private var revision = OperationGeneration()
    private var snapshot: WalletLinkSnapshot?
    private(set) var sources: [WalletAccount] = []
    private(set) var selections: [UUID: String] = [:]
    private(set) var phase = Phase.idle
    private(set) var message: String?
    var includeHistory = false
    /// Sample Values: the sheet's account and budget names are made up.
    private(set) var isPrivacyModeEnabled = false

    init(repository: any WalletImportRepositoryProtocol, budgetID: String, budgetName: String,
         suggestions: [String: String]) {
        self.repository = repository
        self.generation = repository.generation
        self.server = repository.server
        self.budgetID = budgetID
        self.budgetName = budgetName
        self.suggestions = suggestions
    }

    var isAvailable: Bool { repository.isAvailable }
    private var sessionIsCurrent: Bool { generation == repository.generation && server == repository.server }

    func canCreateAccount(in selectedBudgetID: String?) -> Bool {
        !isPrivacyModeEnabled && phase == .choosing && selectedBudgetID == budgetID && sessionIsCurrent
    }

    var isPresented: Bool { sessionIsCurrent && (phase == .choosing || phase == .saving) }
    var canSave: Bool { !isPrivacyModeEnabled && phase == .choosing && !selections.isEmpty && sessionIsCurrent }
    var destinations: [ActualAccount] { sessionIsCurrent ? snapshot?.destinations ?? [] : [] }
    var rows: [Row] {
        guard sessionIsCurrent, let snapshot else { return [] }
        return snapshot.links.map { link in
            let destination = snapshot.destinations.first { $0.id == link.accountID }
            let health = link.health(destination: destination, currency: snapshot.currency, isAvailable: isAvailable)
            return Row(
                link: link, name: destination?.name ?? "Unavailable account",
                status: health.status, state: health.state
            )
        }
    }

    var syncableLinks: [WalletLink] {
        guard sessionIsCurrent, isAvailable else { return [] }
        return snapshot?.syncableLinks ?? []
    }

    func run(_ links: [WalletLink]) async throws -> WalletBankSyncRun {
        guard sessionIsCurrent else { throw CancellationError() }
        let result = try await WalletBankSyncRun.apply(links, repository: repository, budgetID: budgetID, foreground: true)
        guard sessionIsCurrent else { throw CancellationError() }
        await refresh()
        guard sessionIsCurrent else { throw CancellationError() }
        return result
    }

    func updatePrivacyMode(_ isEnabled: Bool) {
        isPrivacyModeEnabled = isEnabled
        if isEnabled && (phase == .authorizing || phase == .offeringSettings || phase == .awaitingReturn) {
            cancel()
        }
    }

    func sourceDisplayName(_ source: WalletAccount) -> String {
        PrivacyDisplay.name(source.name, enabled: isPrivacyModeEnabled, kind: .account, id: source.id.uuidString)
    }

    func destinationDisplayName(_ account: ActualAccount) -> String {
        PrivacyDisplay.name(account.name, enabled: isPrivacyModeEnabled, kind: .account, id: account.id)
    }

    var budgetDisplayName: String {
        PrivacyDisplay.name(budgetName, enabled: isPrivacyModeEnabled, kind: .budget, id: budgetID)
    }

    func destinationName(for source: WalletAccount) -> String {
        destinations.first { $0.id == selections[source.id] }.map(destinationDisplayName) ?? "Skip"
    }

    func occupied(_ accountID: String) -> Bool {
        sessionIsCurrent && snapshot?.links.contains(where: { $0.accountID == accountID }) == true
    }

    func unavailableReason(_ account: ActualAccount, for source: WalletAccount) -> String? {
        if account.bankSyncLinked || occupied(account.id) { return "Unlink the other feed first" }
        if selections.contains(where: { $0.key != source.id && $0.value == account.id }) {
            return "Already selected"
        }
        return nil
    }

    func isSuggestion(_ account: ActualAccount, for source: WalletAccount) -> Bool {
        suggestions[source.id.uuidString.lowercased()] == account.id && unavailableReason(account, for: source) == nil
    }

    func select(_ accountID: String?, for source: WalletAccount) {
        guard !isPrivacyModeEnabled, phase == .choosing, sources.contains(source) else { return }
        if let accountID {
            guard let account = destinations.first(where: { $0.id == accountID }),
                  unavailableReason(account, for: source) == nil else { return }
        }
        selections[source.id] = accountID
    }

    func refresh() async {
        let request = revision.current
        do {
            let value = try await repository.snapshot(budgetID: budgetID)
            guard current(request) else { return }
            snapshot = value
        } catch {
            report(error, request: request)
        }
    }

    func created(_ accountID: String, for source: WalletAccount) async {
        await refresh()
        select(accountID, for: source)
    }

    var offersSettings: Bool { sessionIsCurrent && phase == .offeringSettings }
    var settingsTitle: String { snapshot?.links.isEmpty == false ? "Share another account?" : "Share a Wallet account?" }

    func dismissSettingsPrompt() {
        if phase == .offeringSettings { phase = .idle }
    }

    func openingSettings() {
        guard !isPrivacyModeEnabled, sessionIsCurrent, phase == .offeringSettings || phase == .idle else { return }
        phase = .awaitingReturn
    }

    func settingsUnavailable() {
        guard phase == .awaitingReturn else { return }
        phase = .idle
        message = "Open Settings → Apps → Actualist → Wallet to share accounts."
    }

    func returnedFromSettings() async {
        guard phase == .awaitingReturn, sessionIsCurrent else { return }
        await findAccounts(requestAccess: false)
    }

    func begin() async {
        guard !isPrivacyModeEnabled, phase == .idle, sessionIsCurrent else { return }
        await findAccounts(requestAccess: true)
    }

    private func findAccounts(requestAccess: Bool) async {
        let request = revision.begin()
        phase = .authorizing
        message = nil
        defer { if request == revision.current && phase == .authorizing { phase = .idle } }
        do {
            let shared = try await repository.sharedAccounts(requestAccess: requestAccess)
            guard current(request) else { return }
            let value = try await repository.snapshot(budgetID: budgetID)
            guard current(request) else { return }
            snapshot = value
            let unlinked = shared.filter { source in !value.links.contains { $0.source.id == source.id } }
            sources = unlinked.filter { value.currency.accepts($0.currency) }
            guard !sources.isEmpty else {
                if !unlinked.isEmpty {
                    message = WalletAccessError.currency.localizedDescription
                } else if requestAccess {
                    phase = .offeringSettings
                }
                return
            }
            includeHistory = false
            selections = [:]
            phase = .choosing
        } catch {
            report(error, request: request)
        }
    }

    func cancel() {
        guard phase != .saving else { return }
        revision.begin()
        phase = .idle
        selections = [:]
        sources = []
        message = nil
    }

    func save(now: Date = Date()) async {
        guard canSave else { return }
        let request = revision.current
        phase = .saving
        message = nil
        let cutoff = includeHistory ? now.addingTimeInterval(-14 * 86_400) : now
        let links = sources.compactMap { source in
            selections[source.id].map { WalletLink(source: source, accountID: $0, cutoff: cutoff) }
        }
        do {
            try await repository.link(links, budgetID: budgetID, generation: generation)
            guard current(request) else { return }
            phase = .idle
            cancel()
            await refresh()
        } catch {
            if current(request) {
                phase = .choosing
                await refresh()
                report(error, request: request)
            }
        }
    }

    func unlink(_ link: WalletLink) async {
        guard !isPrivacyModeEnabled, phase == .idle, sessionIsCurrent else { return }
        let request = revision.begin()
        phase = .unlinking
        message = nil
        defer { if revision.current == request { phase = .idle } }
        do {
            try await repository.unlink(link, budgetID: budgetID, generation: generation)
            await refresh()
        } catch {
            report(error, request: request)
        }
    }

    private func current(_ request: Int) -> Bool {
        revision.isCurrent(request, requiringNotCancelled: true) && sessionIsCurrent
    }

    private func report(_ error: Error, request: Int) {
        guard current(request), !error.isCancellation else { return }
        message = (error as? WalletAccessError)?.errorDescription ?? "Couldn’t update Wallet links. Try again."
    }
}
