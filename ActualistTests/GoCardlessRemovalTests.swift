import Foundation
import GRDB
import Testing
@testable import Actualist

@MainActor
struct GoCardlessRemovalTests {
    // Oracle gap: the server mock cannot see endpoint-specific headers, timeout or URLSession errors.
    @Test(arguments: ["ok", "error", "unknown", "unsupported"])
    func removalUsesServerWideCredentialsAndRequiresOK(answer: String) async throws {
        let endpoint = StubHTTPEndpoint()
        endpoint.respond(sequence: [.init(statusCode: answer == "unsupported" ? 404 : 200, body: #"{"status":"\#(answer)"}"#)])
        let keychain = KeychainStore(service: UUID().uuidString, account: "token", backend: FakeKeychainBackend())
        let store = LocalFirstActualStore(keychain: keychain, transportSession: endpoint.makeSession())
        let primary = URL(string: "https://primary.example")!
        let fallback = URL(string: "https://fallback.example/budget")!
        store.openedServerURLString = primary.absoluteString
        store.fallbackServerURLString = fallback.absoluteString
        store.notePrimaryUnreachable(primary: primary, fallback: fallback)
        let route = try store.bankSync.bankSyncRoute()
        _ = try store.transports.goCardlessTransport(for: route.url, role: route.role)
        try store.saveCustomHTTPHeaders(.init(
            primary: nil,
            fallback: try EndpointCustomHTTPHeaders(url: fallback, headers: [.init(name: "X-Extra", value: "fallback")])
        ))
        let client = try store.transports.goCardlessTransport(for: route.url, role: route.role)
        do {
            try await client.removeAccount(requisitionID: "synthetic", token: "synthetic-token")
            #expect(answer == "ok")
        } catch {
            #expect(answer != "ok")
        }
        #expect(endpoint.requests.count == 1)
        let request = try #require(endpoint.lastRequest)
        #expect(request.url?.absoluteString == "https://fallback.example/budget/gocardless/remove-account")
        #expect(request.httpMethod == "POST")
        #expect(request.timeoutInterval == 60)
        #expect(request.value(forHTTPHeaderField: "X-Extra") == "fallback")
        #expect(request.value(forHTTPHeaderField: "X-ACTUAL-FILE-ID") == nil)
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
    }

    // Oracle gap: cancellation and replacement of an Actualist opening while a POST is in flight.
    @Test(arguments: ["before", "during", "replaceDuringRefresh", "replaceDuringPost"])
    func interruptionPreservesOnlyCommittedWork(point: String) async throws {
        let (store, transport, review) = try await linkedStore()
        let opening = try #require(store.session)
        opening.bankSync.generationByAccount["checking"] = UUID()
        if point.hasPrefix("replace") {
            let replacement = try await TestDatabaseFixtures.openedDatabase(at: LocalFirstActualStoreTests().makeSQLiteFixture())
            let replace: @MainActor () throws -> Void = {
                store.closeOpenBudget()
                try store.keychain.saveActualSyncToken("replacement")
                store.installTestSession(database: replacement, budgetID: "budget")
                store.openedServerURLString = "https://replacement.example"
            }
            if point == "replaceDuringRefresh" {
                try await store.transactions.refreshTransactions(budgetID: "budget", scope: .account("checking"), query: .all)
                store.seams.transactionFeedPageReadHook = { _, _, _, _ in try replace() }
            } else {
                transport.onRemoval = { try replace() }
            }
        } else {
            transport.onRemoval = { withUnsafeCurrentTask { $0?.cancel() } }
        }
        defer {
            transport.onRemoval = nil
            store.seams.transactionFeedPageReadHook = nil
        }
        let task = Task {
            if point == "before" { withUnsafeCurrentTask { $0?.cancel() } }
            return try await store.accountLifecycle.commitAccountLifecycleAndRefresh(reviewed: review)
        }
        if point == "before" {
            await #expect(throws: CancellationError.self) { try await task.value }
            #expect(opening.bankSync.generationByAccount["checking"] != nil)
        } else {
            await #expect(throws: AccountLifecycleCommandError.unlinkedBeforeClose) { try await task.value }
            #expect(opening.bankSync.generationByAccount["checking"] == nil)
        }
        #expect(transport.calls == (point == "before" || point == "replaceDuringRefresh" ? 0 : 1))
        #expect(try await opening.database.pendingLocalSyncMessageCount() == (point == "before" ? 0 : 7))
        #expect(try await ActionLogStorageSQL.recentBudgetActions(in: opening.database).isEmpty)
        if point.hasPrefix("replace") {
            let replacement = try #require(store.database)
            #expect(replacement !== opening.database)
            #expect(try await replacement.pendingLocalSyncMessageCount() == 0)
        }
    }

    // Oracle gap: a peer can change the reviewed facts before unlink or while removal is suspended.
    @Test(arguments: ["before", "rename", "relink"])
    func changedReviewCannotAuthorizeAnotherWrite(change: String) async throws {
        let (store, transport, review) = try await linkedStore()
        let database = try #require(store.database)
        let queue = await database.queue
        let rename = "UPDATE accounts SET name = 'Changed' WHERE id = 'checking'"
        if change == "before" {
            try await queue.write { try $0.execute(sql: rename) }
        }
        transport.onRemoval = {
            #expect(try await database.pendingLocalSyncMessageCount() == 7)
            #expect(try await ActionLogStorageSQL.recentBudgetActions(in: database).isEmpty)
            try await queue.write { db in
                try db.execute(sql: change == "rename" ? rename :
                    "UPDATE accounts SET bank = 'bank', account_sync_source = 'goCardless' WHERE id = 'checking'")
            }
        }
        let result = try await store.accountLifecycle.commitAccountLifecycleAndRefresh(reviewed: review)
        guard case .reviewChanged(let fresh) = result else {
            Issue.record("Expected a new review")
            return
        }
        #expect(!fresh.account.isClosed)
        #expect((fresh.bankLink != nil) == (change != "rename"))
        #expect(transport.calls == (change == "before" ? 0 : 1))
        #expect(try await database.pendingLocalSyncMessageCount() == (change == "before" ? 0 : 7))
    }

    // Oracle gap: GoCardless must never receive a POST for an impossible action, even on resubmission.
    @Test(arguments: ["emptyID", "duplicate", "schema", "emptyDelete", "forceDelete"])
    func blockedActionKeepsAuthorization(reason: String) async throws {
        let transfer = reason == "duplicate" || reason == "schema"
        let missingTombstone = reason == "emptyDelete" || reason == "forceDelete"
        let sql = switch reason {
        case "emptyID": "UPDATE payees SET id = '' WHERE transfer_acct = 'checking';"
        case "duplicate": "INSERT INTO payees VALUES ('duplicate', '', 'savings', 0);"
        case "schema": "ALTER TABLE transactions RENAME COLUMN notes TO old_notes;"
        case "emptyDelete": "DELETE FROM transactions;"
        default: ""
        }
        let (store, transport, _) = try await linkedStore(extraSQL: """
            \(sql)
            \(missingTombstone ? "ALTER TABLE accounts RENAME COLUMN tombstone TO old_tombstone;" : "")
            \(transfer ? "UPDATE transactions SET amount = 100;" : "")
            """)
        let database = try #require(store.database)
        let action: AccountLifecycleRequestedAction = transfer || reason == "emptyDelete"
            ? .close(destinationAccountID: transfer ? "savings" : nil, categoryID: nil) : .forceDelete
        let review = try await store.accountLifecycle.accountLifecycleReview(request: .init(
            budgetID: "budget", accountID: "checking", requestedAction: action
        ))
        let blocker: AccountLifecycleBlocker = missingTombstone || reason == "schema"
            ? .writeSchemaUnavailable : (transfer ? .missingTransferPayee : .missingDeletionPayee)
        #expect(review.blockers == [blocker])
        #expect(review.resolvedAction == nil)
        #expect(review.bankLink?.provider == .goCardless)
        let result = try await store.accountLifecycle.commitAccountLifecycleAndRefresh(reviewed: review)
        #expect(result == .reviewChanged(review))
        #expect(transport.calls == 0)
        #expect(try await database.pendingLocalSyncMessageCount() == 0)
    }

    private func linkedStore(extraSQL: String = "") async throws -> (LocalFirstActualStore, Removal, AccountLifecycleReview) {
        let bundle = try await LocalFirstActualStoreTests().makeOpenedWritableStoreBundle(additionalFixtureSQL: """
            UPDATE transactions SET amount = 0 WHERE id = 'txn';
            ALTER TABLE accounts ADD COLUMN account_sync_source TEXT;
            ALTER TABLE accounts ADD COLUMN bank TEXT;
            UPDATE accounts SET bank = 'bank', account_sync_source = 'goCardless' WHERE id = 'checking';
            CREATE TABLE banks (id TEXT PRIMARY KEY, bank_id TEXT, name TEXT);
            INSERT INTO banks VALUES ('bank', 'requisition', 'Test');
            \(extraSQL)
            """)
        let removal = Removal()
        let store = LocalFirstActualStore(
            keychain: bundle.keychain, fileManager: bundle.fileManager, goCardlessTransportFactory: { _ in removal },
            pendingLocalMessageFlushRetryDelays: []
        )
        store.installTestSession(database: try #require(bundle.store.database), budgetID: "budget")
        store.openedServerURLString = "https://sync.example"
        try store.keychain.saveActualSyncToken("synthetic-token")
        let review = try await store.accountLifecycle.accountLifecycleReview(request: .init(
            budgetID: "budget", accountID: "checking", requestedAction: .close(destinationAccountID: nil, categoryID: nil)
        ))
        #expect(review.bankLink?.identity.remoteAccountID == nil)
        if extraSQL.isEmpty { #expect(review.resolvedAction == .closeAtZero) }
        return (store, removal, review)
    }

    @MainActor
    private final class Removal: GoCardlessServerTransport {
        var onRemoval: (@MainActor () async throws -> Void)?
        var calls = 0
        func removeAccount(requisitionID: String?, token: String) async throws {
            calls += 1
            try await onRemoval?()
        }
    }
}
