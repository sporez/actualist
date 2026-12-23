import Foundation
import Observation
import Testing
@testable import Actualist

@MainActor
final class TestWalletClient: WalletFinanceClient {
    var isAvailable = true
    var shared = [WalletAccount(id: UUID(), name: "Cash", currency: "USD")]
    var requests: [Bool] = []
    var error: WalletAccessError?
    var onAccess: (() -> Void)?
    var fields: [WalletTransactionFields] = []
    var currentBalance: Int?
    var queries: [(UUID, Date)] = []
    var balanceRequests = 0

    func transactions(
        for account: WalletAccount, since cutoff: Date, through end: Date
    ) async throws -> [WalletTransactionFields] {
        queries.append((account.id, cutoff))
        return fields
    }

    func balance(for account: WalletAccount, includingPending: Bool, currency: BudgetCurrency) async throws -> Int? {
        balanceRequests += 1
        return currentBalance
    }

    func accounts(requestAccess: Bool) async throws -> [WalletAccount] {
        requests.append(requestAccess)
        onAccess?()
        if let error { throw error }
        return shared
    }
}

@MainActor
struct WalletImportCoordinatorTests {
    @Test(arguments: [false, true])
    func pickerSuggestionNeverGrantsConsentAndCutoffSurvivesReload(history: Bool) async throws {
        let store = try await LocalFirstActualStoreTests().makeOpenedWritableStore()
        store.openedServerURLString = "https://budget.example.com"
        let client = TestWalletClient()
        let source = client.shared[0]
        let repository = WalletImportWorkflows(store: store, client: client)
        let model = WalletImportCoordinator(repository: repository, budgetID: "group-1", budgetName: "House",
                                            suggestions: [source.id.uuidString.lowercased(): "checking"])
        await model.refresh()
        #expect(model.rows.isEmpty && client.requests.isEmpty)
        await model.begin()
        let account = try #require(model.destinations.first { $0.id == "checking" })
        #expect(model.isSuggestion(account, for: source))
        #expect(!model.includeHistory && !model.canSave)
        model.select(account.id, for: source)
        model.includeHistory = history
        let now = Date()
        let accounts = AccountsViewModel()
        func state() -> ActualBankSyncState? {
            accounts.syncState(for: account, wallet: repository.cachedLinks(budgetID: "group-1"))
        }
        let linked = TestLatch()
        let before = withObservationTracking { state() } onChange: { linked.trip() }
        #expect(before == nil)
        model.updatePrivacyMode(true)
        #expect(!model.canSave && !model.canCreateAccount(in: "group-1"))
        await model.save(now: now)
        #expect(model.rows.isEmpty && !linked.isOpen)
        model.updatePrivacyMode(false)
        await model.save(now: now)
        #expect(linked.isOpen && state() == .healthy)
        #expect(repository.cachedLinks(budgetID: "group-2") == nil)
        #expect(client.requests == [true, false])
        let link = try #require(model.rows.first?.link)
        #expect(abs(link.cutoff.timeIntervalSince(now) + (history ? 1_209_600 : 0)) < 0.001)
        store.openedServerURLString = "https://other.example.com"
        #expect(state() == nil)
        await model.refresh()
        #expect(model.rows.isEmpty)
        store.openedServerURLString = "https://budget.example.com"
        await model.refresh()
        #expect(model.rows.first?.id == link.id)
        #expect(state() == .healthy)
        let unlinked = TestLatch()
        withObservationTracking { _ = state() } onChange: { unlinked.trip() }
        model.updatePrivacyMode(true)
        await model.unlink(link)
        #expect(!unlinked.isOpen && state() == .healthy)
        model.updatePrivacyMode(false)
        await model.unlink(link)
        #expect(unlinked.isOpen && state() == nil)
        #expect(model.rows.isEmpty)
    }

    @Test func permissionAndDestinationAreRecheckedBeforeSaving() async throws {
        let store = try await LocalFirstActualStoreTests().makeOpenedWritableStore()
        store.openedServerURLString = "https://budget.example.com"
        let client = TestWalletClient()
        client.shared.append(WalletAccount(id: UUID(), name: "Card", currency: "USD"))
        let repository = WalletImportWorkflows(store: store, client: client)
        let model = WalletImportCoordinator(repository: repository, budgetID: "group-1", budgetName: "House", suggestions: [:])
        client.error = .denied
        await model.begin()
        #expect(!model.isPresented && model.message != nil)
        client.error = nil
        await model.begin()
        let first = client.shared[0]
        model.select("checking", for: first)
        model.select("checking", for: client.shared[1])
        #expect(model.selections.count == 1)
        #expect(!model.canCreateAccount(in: "another"))
        #expect(model.canCreateAccount(in: "group-1"))
        client.shared.removeFirst()
        await model.save()
        #expect(model.isPresented && model.rows.isEmpty && model.message != nil)
        model.cancel()
        await model.begin()
        model.select("checking", for: client.shared[0])
        client.onAccess = { store.reset() }
        await model.save()
        #expect(model.rows.isEmpty && !model.canSave)
    }

    @Test func returningFromWalletSettingsOffersOnlyNewAccountsOnce() async throws {
        let store = try await LocalFirstActualStoreTests().makeOpenedWritableStore()
        store.openedServerURLString = "https://budget.example.com"
        let client = TestWalletClient()
        let repository = WalletImportWorkflows(store: store, client: client)
        let model = WalletImportCoordinator(repository: repository, budgetID: "group-1", budgetName: "Home", suggestions: [:])
        let existing = WalletLink(source: client.shared[0], accountID: "checking", cutoff: Date())
        try await repository.link([existing], budgetID: "group-1", generation: repository.generation)
        await model.begin()
        #expect(model.offersSettings && model.message == nil)
        model.dismissSettingsPrompt()
        let beforeReturn = client.requests
        await model.returnedFromSettings()
        #expect(client.requests == beforeReturn)
        await model.begin()
        model.openingSettings()
        model.dismissSettingsPrompt()
        await model.returnedFromSettings()
        #expect(model.phase == .idle && client.requests.last == false)
        await model.begin()
        model.openingSettings()
        let card = WalletAccount(id: UUID(), name: "Card", currency: "USD")
        client.shared.append(card)
        await model.returnedFromSettings()
        #expect(model.sources == [card] && model.isPresented && !model.canSave && !model.includeHistory)
        model.select("checking", for: card)
        #expect(!model.canSave)
        model.select("savings", for: card)
        await model.returnedFromSettings()
        #expect(model.canSave)
        await model.save()
        #expect(model.rows.map(\.link.accountID) == ["checking", "savings"])
        #expect(model.rows.first?.link.id == existing.id)
        await model.begin()
        model.openingSettings()
        let priorRequests = client.requests
        store.reset()
        await model.returnedFromSettings()
        #expect(client.requests == priorRequests && !model.isPresented)
    }

    @Test func anExistingFeedRefusesTheEntireSelection() async throws {
        let store = try await LocalFirstActualStoreTests().makeOpenedWritableStore()
        store.openedServerURLString = "https://budget.example.com"
        let client = TestWalletClient()
        let repository = WalletImportWorkflows(store: store, client: client)
        let saved = WalletLink(source: client.shared[0], accountID: "checking", cutoff: Date())
        try await repository.link([saved], budgetID: "group-1", generation: repository.generation)
        let other = WalletAccount(id: UUID(), name: "Card", currency: "USD")
        client.shared.append(other)
        let second = WalletLink(source: other, accountID: "checking", cutoff: Date())
        await #expect(throws: WalletAccessError.destinationChanged) {
            try await repository.link([second], budgetID: "group-1", generation: repository.generation)
        }
        let current = try await repository.snapshot(budgetID: "group-1")
        #expect(current.links.map(\.id) == [saved.id])
    }

    @Test func walletLinksPersistInAppSettings() throws {
        var settings = AppSettings()
        settings.walletAccountLinksByBudgetID = ["budget": ["wallet-a": "checking"]]
        let decoded = try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(settings))
        #expect(decoded.walletAccountLinksByBudgetID == ["budget": ["wallet-a": "checking"]])

        let legacy = try JSONDecoder().decode(AppSettings.self, from: Data("{}".utf8))
        #expect(legacy.walletAccountLinksByBudgetID.isEmpty)
    }
}
