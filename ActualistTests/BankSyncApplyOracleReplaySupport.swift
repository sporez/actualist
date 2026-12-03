import Foundation
import GRDB
@testable import Actualist

/// Replays a BankSync oracle case through the whole production Bank Sync path of the store:
/// `BankSyncPlanWorkflows.downloadBankSyncRun` then `BankSyncWorkflows.applyBankSyncPlan` (the
/// reviewed Sync All), or `BankSyncWorkflows.backgroundBankSyncApply`. The server's SimpleFIN routes
/// answer with what Actual's sync server recorded for the case. Compared with Actual's
/// `simplefin-batch-sync` handler: the transactions and payees, and the case account's
/// `bank_sync_status`, whether `last_sync` was stamped, and `balance_current`.
@MainActor
enum BankSyncApplyOracleReplay {
    enum Path: Sendable {
        case review
        case background
    }

    private static let budgetID = "budget"

    static func replay(_ entry: [String: Any], fixture: BankSyncOracleFixture, path: Path) async throws -> (expected: OracleValue, actual: OracleValue) {
        let permit = await OracleReplayGate.shared.acquire()
        defer { permit.release() }
        let call = try OracleJSON.object(entry["call"], "call")
        let input = try OracleJSON.object(entry["input"], "input")
        let accountID = try OracleJSON.string(call, "accountId")
        guard call["serverAnswer"] is [String: Any] else {
            throw OracleReplayError.malformedFixture("\(entry["id"] ?? "case") names no recorded server answer")
        }

        let directory = FileManager.default.temporaryDirectory
            .appending(path: "BankSyncApplyOracleReplay-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let database = try await OracleReplayDatabase.starter(at: directory.appending(path: "db.sqlite"), localNodeID: "node1")
        try await BankSyncOracleReplay.seed(
            database,
            tables: fixture.worldTables.merging(input) { _, caseRows in caseRows },
            prefs: try OracleJSON.object(OracleJSON.object(entry["setup"], "setup")["prefs"], "prefs")
        )

        // The server answers /simplefin/transactions with the recorded answer, keyed by the remote id.
        let remoteID = try await remoteAccountID(accountID, in: database)
        let download = try SimpleFINReplayDownloads.server(call, accountID: remoteID)
        let transport = LocalFirstActualStoreTests.StubSimpleFINTransport(
            support: .configured,
            remoteAccounts: [],
            response: SimpleFINTransactionsResponse(downloads: [remoteID: download], errorType: nil, errorCode: nil)
        )
        let keychain = KeychainStore(service: UUID().uuidString, account: "token", backend: FakeKeychainBackend())
        try keychain.saveActualSyncToken("synthetic-token")
        let store = LocalFirstActualStore(keychain: keychain, simpleFINTransportFactory: { _ in transport })
        store.openedBudgetID = budgetID
        store.database = database
        store.openedServerURLString = "https://sync.example"
        store.openedCloudFileID = "budget-file-1"

        switch path {
        case .review:
            // The Bank Sync screen: download, review, then apply each plan. A plan with a problem
            // cannot be applied; only its account's status is written.
            let run = try await store.bankSyncPlans.downloadBankSyncRun(accountIDs: [accountID], budgetID: budgetID)
            for plan in run.plans {
                do {
                    _ = try await store.bankSync.applyBankSyncPlan(plan, budgetID: budgetID)
                } catch BankSyncWorkflows.BankSyncStoreError.unresolvedProblems {
                    continue
                } catch let error as BankSyncCommittedRefreshError {
                    _ = error.result
                }
            }
        case .background:
            do {
                _ = try await store.bankSync.backgroundBankSyncApply(
                    request: BankSyncBackgroundApplyRequest(budgetID: budgetID, notificationID: nil)
                )
            } catch BankSyncWorkflows.BankSyncStoreError.unresolvedProblems {
                // Refused before any row; the unreadable account's status is written.
            } catch is BankSyncCommittedRefreshError {
                // Committed; only the reload after it failed.
            }
        }

        var actual = try await BankSyncOracleReplay.readState(database, input: input, worldTables: fixture.worldTables)
        var expected = try BankSyncOracleReplay.expectedState(entry, input: input, worldTables: fixture.worldTables)
        if case .object(var fields) = actual {
            fields["account"] = try await accountCells(accountID, in: database)
            actual = .object(fields)
        }
        if case .object(var fields) = expected {
            fields["account"] = try expectedAccountCells(entry, accountID: accountID)
            expected = .object(fields)
        }
        return (expected, actual)
    }

    private static func remoteAccountID(_ accountID: String, in database: BudgetDatabase) async throws -> String {
        let queue = await database.queue
        let remote = try await queue.read { db in
            try String.fetchOne(db, sql: "SELECT account_id FROM accounts WHERE id = ?", arguments: [accountID])
        }
        guard let remote else { throw OracleReplayError.malformedFixture("\(accountID) has no remote account id") }
        return remote
    }

    /// The account's sync cells as Actualist stored them; `last_sync` only as stamped or not, since
    /// both sides take it from their own clock.
    private static func accountCells(_ accountID: String, in database: BudgetDatabase) async throws -> OracleValue {
        let queue = await database.queue
        let values = try await queue.read { db -> [OracleValue]? in
            guard let row = try Row.fetchOne(db, sql: "SELECT balance_current, last_sync, bank_sync_status FROM accounts WHERE id = ?", arguments: [accountID]) else {
                return nil
            }
            return ["balance_current", "last_sync", "bank_sync_status"].map { OracleValue.databaseValue(row[$0] as DatabaseValue) }
        }
        return cells(balance: values?[0] ?? .null, lastSync: values?[1] ?? .null, status: values?[2] ?? .null)
    }

    private static func expectedAccountCells(_ entry: [String: Any], accountID: String) throws -> OracleValue {
        let after = try OracleJSON.object(entry["after"], "after")
        let accounts = try OracleJSON.objects(after["accounts"], "after.accounts")
        guard let row = accounts.first(where: { $0["id"] as? String == accountID }) else {
            throw OracleReplayError.malformedFixture("after.accounts has no \(accountID)")
        }
        func value(_ key: String) -> OracleValue { (try? OracleValue(json: row[key] ?? NSNull())) ?? .null }
        return cells(balance: value("balance_current"), lastSync: value("last_sync"), status: value("bank_sync_status"))
    }

    private static func cells(balance: OracleValue, lastSync: OracleValue, status: OracleValue) -> OracleValue {
        let stamped: Bool
        switch lastSync {
        case .null: stamped = false
        case .string(let text): stamped = !text.isEmpty
        default: stamped = true
        }
        return .object([
            "balance_current": balance,
            "last_sync": .string(stamped ? "stamped" : "none"),
            "bank_sync_status": status,
        ])
    }
}
