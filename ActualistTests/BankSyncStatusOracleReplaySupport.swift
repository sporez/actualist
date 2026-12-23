import Foundation
import GRDB
@testable import Actualist

/// Replays the BankSyncStatus contract (`scripts/bank-sync-status-parity/README.md`): the status each
/// provider answer or failure leaves on an account in Actual's bank-sync handlers, and how a stored
/// status reads. A sync case runs through the production Bank Sync path of the store, reviewed
/// (`downloadBankSyncRun` then `applyBankSyncPlan`) or background (`backgroundBankSyncApply`), with
/// transport stubs answering what the sync server answered; the provider's answer is decoded by the
/// production clients. Compared after every step: each account's stored `bank_sync_status`, and
/// whether `last_sync` was kept or replaced.
@MainActor
enum BankSyncStatusOracleReplay {
    static let domain = "BankSyncStatus"
    static let fileName = "bank-sync-status-contract.json"
    static let manifestName = "bank-sync-status-manifest.json"
    private static let budgetID = "budget"

    enum Path: Sendable {
        case review
        case background
    }

    static func fixture() throws -> OracleFixtureCases {
        try OracleFixtureCases(domain: domain, fileName: fileName, outputKey: "results")
    }

    // MARK: Stubs

    /// The server's SimpleFIN routes: configured, no remote accounts, and the answer of the step.
    actor SimpleFINStub: SimpleFINServerTransport {
        private var answer: Result<SimpleFINTransactionsResponse?, ActualAPIError> = .success(nil)

        func setAnswer(_ answer: Result<SimpleFINTransactionsResponse?, ActualAPIError>) {
            self.answer = answer
        }

        func simpleFINStatus(fileID: String, token: String) async throws -> BankSyncServerSupport { .configured }

        func simpleFINAccounts(fileID: String, token: String) async throws -> [SimpleFINRemoteAccount]? { [] }

        func simpleFINTransactions(
            fileID: String,
            token: String,
            accountIDs: [String],
            startDates: [String]
        ) async throws -> SimpleFINTransactionsResponse? {
            try answer.get()
        }
    }

    /// What `post` threw in loot-core, as the client reports the same failure.
    private static func apiError(_ counterpart: String) throws -> ActualAPIError {
        switch counterpart {
        case "timeout": .transport(.timedOut)
        case "offline": .transport(.notConnectedToInternet)
        case "http500": .httpStatus(500)
        case "http401": .httpStatus(401)
        case "decoding": .decoding
        case "rejected": .serverRejected(status: nil, reason: .unknown)
        default: throw OracleReplayError.malformedFixture("unknown failure \(counterpart)")
        }
    }

    private static func envelope(_ response: Any) throws -> Data {
        try JSONSerialization.data(withJSONObject: ["status": "ok", "data": response])
    }

    private static func simpleFINAnswer(_ step: [String: Any]) throws -> Result<SimpleFINTransactionsResponse?, ActualAPIError> {
        if let failure = step["failure"] as? [String: Any] {
            return .failure(try apiError(try OracleJSON.string(failure, "actualist")))
        }
        do {
            return .success(try SimpleFINDownloadDecoder.decodeTransactionsResponse(
                from: try envelope(step["response"] ?? [:])
            ))
        } catch {
            return .failure(.decoding)
        }
    }

    private static func enableBankingAnswer(_ answer: [String: Any]) throws -> Result<BankSyncAccountDownload?, ActualAPIError> {
        if let failure = answer["failure"] as? [String: Any] {
            return .failure(try apiError(try OracleJSON.string(failure, "actualist")))
        }
        do {
            return .success(try ActualServerEnableBankingClient.decodeTransactionsResponse(
                from: try envelope(answer["response"] ?? [:])
            ))
        } catch {
            return .failure(.decoding)
        }
    }

    // MARK: Expected

    /// The oracle's stored status and last_sync after every step.
    static func expected(_ entry: [String: Any]) throws -> OracleValue {
        .object(["steps": .array(try OracleJSON.objects(entry["results"], "results").map { result in
            .object([
                "ledger": try OracleValue(json: result["ledger"] ?? NSNull()),
                "balances": try OracleValue(json: result["balances"] ?? NSNull()),
                "status": try OracleValue(json: result["status"] ?? NSNull()),
                "lastSync": try OracleValue(json: result["lastSync"] ?? NSNull()),
            ])
        })])
    }

    // MARK: Actual

    static func actual(_ entry: [String: Any], path: Path) async throws -> OracleValue {
        let permit = await TestFixtureGate.shared.acquire()
        defer { permit.release() }
        let accounts = try OracleJSON.objects(entry["accounts"], "accounts")
        let steps = try OracleJSON.objects(entry["steps"], "steps")
        let seededLastSync = try OracleJSON.string(OracleJSON.object(
            try fixtureRoot()["environment"], "environment"
        ), "seededLastSync")

        let directory = FileManager.default.temporaryDirectory
            .appending(path: "BankSyncStatusOracleReplay-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let database = try await OracleReplayDatabase.starter(at: directory.appending(path: "db.sqlite"), localNodeID: "node1")
        try await seed(database, accounts: accounts, lastSync: seededLastSync)

        let simpleFIN = SimpleFINStub()
        let enableBanking = EnableBankingTestSupport.StubTransport()
        let keychain = KeychainStore(service: UUID().uuidString, account: "token", backend: FakeKeychainBackend())
        try keychain.saveActualSyncToken("synthetic-token")
        let store = LocalFirstActualStore(
            keychain: keychain,
            simpleFINTransportFactory: { _ in simpleFIN },
            enableBankingTransportFactory: { _ in enableBanking }
        )
        store.installTestSession(database: database, budgetID: budgetID, fileID: "budget-file-1")
        store.openedServerURLString = "https://sync.example"

        var results: [OracleValue] = []
        for step in steps {
            switch step["op"] as? String {
            case "unlink":
                try? await store.bankSync.unlinkBankAccount(try OracleJSON.string(step, "account"), budgetID: budgetID)
            case "relink":
                let remote = try OracleJSON.object(step["remote"], "remote")
                try await store.bankSync.linkBankAccount(
                    try OracleJSON.string(step, "account"),
                    to: SimpleFINRemoteAccount(
                        accountID: try OracleJSON.string(remote, "account_id"),
                        name: try OracleJSON.string(remote, "name"),
                        balance: nil,
                        currency: nil,
                        institution: remote["institution"] as? String,
                        orgName: nil,
                        orgDomain: remote["orgDomain"] as? String,
                        orgID: nil
                    ),
                    budgetID: budgetID
                )
            default:
                try await sync(
                    step, accounts: accounts, store: store, simpleFIN: simpleFIN, enableBanking: enableBanking,
                    database: database, seededLastSync: seededLastSync, path: path
                )
            }
            results.append(try await read(database, accounts: accounts, lastSync: seededLastSync))
        }
        return .object(["steps": .array(results)])
    }

    private static func fixtureRoot() throws -> [String: Any] {
        let url = try ParityOraclePin.fixtureURL(domain).appending(path: fileName)
        return try OracleJSON.object(OracleJSONFileCache.jsonObject(at: url), fileName)
    }

    /// One Sync All over the accounts that are linked now. A run that fails ends there: what each
    /// side stored for it is what is compared.
    private static func sync(
        _ step: [String: Any],
        accounts: [[String: Any]],
        store: LocalFirstActualStore,
        simpleFIN: SimpleFINStub,
        enableBanking: EnableBankingTestSupport.StubTransport,
        database: BudgetDatabase,
        seededLastSync: String,
        path: Path
    ) async throws {
        await simpleFIN.setAnswer(try simpleFINAnswer(step))
        for (accountID, answer) in (step["answers"] as? [String: Any]) ?? [:] {
            let remoteID = try accounts.first { $0["id"] as? String == accountID }
                .flatMap { $0["remoteID"] as? String }
                .unwrap(or: OracleReplayError.malformedFixture("answer for \(accountID) names no remote account"))
            await enableBanking.setAnswer(try enableBankingAnswer(try OracleJSON.object(answer, "answer")), for: remoteID)
        }
        let database = try store.requireDatabase(for: budgetID)
        let linkedIDs = try await BankSyncLinkSQL.bankSyncLinkedAccounts(in: database)
            .filter { BankSyncProviderKind(syncSource: $0.syncSource) != nil }
            .map(\.id)
        switch path {
        case .review:
            guard !linkedIDs.isEmpty else { return }
            do {
                let run = try await store.bankSyncPlans.downloadBankSyncRun(accountIDs: linkedIDs, budgetID: budgetID)
                for initial in run.saveOrder(run.plans) {
                    let plan = try await run.reconcile?(initial) ?? initial
                    do {
                        _ = try await store.bankSync.applyBankSyncPlan(plan, budgetID: budgetID)
                    } catch BankSyncWorkflows.BankSyncStoreError.unresolvedProblems, is BankSyncCommittedRefreshError {
                        continue
                    }
                }
            } catch {
                // The run failed; the statuses it recorded, if any, are read back.
            }
        case .background:
            // Actual's server does not pace SimpleFIN, so every step must be able to download:
            // forget this device's last background request and age the stamps an earlier step wrote.
            try await allowBackgroundDownload(database, seededLastSync: seededLastSync)
            do {
                _ = try await store.bankSync.backgroundBankSyncApply(
                    request: BankSyncBackgroundApplyRequest(budgetID: budgetID, notificationID: nil)
                )
            } catch {
                // As above.
            }
        }
    }

    /// Makes the next background run due: forgets this device's last SimpleFIN request and ages every
    /// `last_sync` an earlier step stamped, which still reads as stamped, not kept.
    private static func allowBackgroundDownload(_ database: BudgetDatabase, seededLastSync: String) async throws {
        let queue = await database.queue
        try await queue.write { db in
            if try db.tableExists("actualist_simplefin_background_attempt") {
                try db.execute(sql: "DELETE FROM actualist_simplefin_background_attempt")
            }
            try db.execute(
                sql: "UPDATE accounts SET last_sync = '1000000000000' WHERE last_sync IS NOT NULL AND last_sync != ?",
                arguments: [seededLastSync]
            )
        }
    }

    // MARK: Database

    private static func seed(_ database: BudgetDatabase, accounts: [[String: Any]], lastSync: String) async throws {
        struct Seeded: Sendable {
            let id: String
            let remoteID: String?
            let source: String?
            let status: String?
            let transfer: Bool
            let state: String?
            let investment: Bool
            let first: Bool
            let linked: Bool
        }
        let seeded = try accounts.map { account in
            Seeded(
                id: try OracleJSON.string(account, "id"),
                remoteID: account["remoteID"] as? String,
                source: account["source"] as? String,
                status: account["status"] as? String,
                transfer: account["transfer"] as? Bool == true,
                state: account["state"] as? String,
                investment: account["investment"] as? Bool == true,
                first: account["first"] as? Bool == true,
                linked: account["linked"] as? Bool == true
            )
        }
        let queue = await database.queue
        try await queue.write { db in
            try db.execute(sql: "DELETE FROM transactions")
            try db.execute(sql: "DELETE FROM banks")
            try db.execute(sql: "DELETE FROM accounts")
            if seeded.contains(where: \.transfer) {
                try db.execute(sql: """
                    INSERT INTO category_groups (id, name) VALUES ('food', 'Food');
                    INSERT INTO categories (id, name, cat_group) VALUES ('coffee', 'Coffee', 'food');
                    INSERT INTO category_mapping (id, transferId) VALUES ('coffee', 'coffee');
                    INSERT INTO rules (id, stage, conditions_op, conditions, actions, tombstone)
                    VALUES ('transfer', 'pre', 'and', '[{"field":"imported_payee","op":"is","value":"Westbound","type":"string"}]',
                        '[{"field":"description","op":"set","value":"to-acct-sfin-b","type":"id"},{"field":"category","op":"set","value":"coffee","type":"id"}]', 0);
                    """)
                for account in seeded {
                    try db.execute(sql: "INSERT INTO payees (id, name, transfer_acct) VALUES (?, '', ?)",
                                   arguments: ["to-" + account.id, account.id])
                    try db.execute(sql: "INSERT INTO payee_mapping (id, targetId) VALUES (?, ?)",
                                   arguments: ["to-" + account.id, "to-" + account.id])
                }
            }
            for (index, account) in seeded.enumerated() {
                let bankID = account.linked ? "bank-\(account.id)" : nil
                try db.execute(
                    sql: """
                        INSERT INTO accounts (id, name, offbudget, closed, tombstone, account_id, account_sync_source,
                                              bank, last_sync, bank_sync_status)
                        VALUES (?, ?, 0, 0, 0, ?, ?, ?, ?, ?)
                        """,
                    arguments: [account.id, "Synthetic \(index) \(account.id)", account.remoteID.flatMap { account.linked ? $0 : nil },
                                account.linked ? account.source : nil, bankID, lastSync, account.status]
                )
                if let state = account.state {
                    try db.execute(sql: "UPDATE accounts SET tombstone = ?, closed = ? WHERE id = ?",
                                   arguments: [state == "deleted", state == "closed", account.id])
                }
                if let bankID {
                    try db.execute(
                        sql: "INSERT INTO banks (id, bank_id, name, tombstone) VALUES (?, ?, 'Synthetic Bank', 0)",
                        arguments: [bankID, account.remoteID]
                    )
                    if account.investment {
                        try db.execute(sql: "INSERT INTO preferences (id, value) VALUES (?, 'false')",
                                       arguments: ["sync-import-transactions-\(account.id)"])
                    }
                    if account.first { continue }
                    try db.execute(
                        sql: """
                            INSERT INTO transactions (id, acct, date, amount, isParent, isChild, tombstone, sort_order)
                            VALUES (?, ?, 20200101, ?, 0, 0, 0, 1000)
                            """,
                        arguments: ["anchor-\(account.id)", account.id, account.investment || account.transfer ? 10000 : 100]
                    )
                }
            }
        }
    }

    private static func read(_ database: BudgetDatabase, accounts: [[String: Any]], lastSync seeded: String) async throws -> OracleValue {
        let queue = await database.queue
        let rows = try await queue.read { db in
            try Row.fetchAll(db, sql: "SELECT id, bank_sync_status, last_sync FROM accounts").map { row in
                (id: row["id"] as String?, status: row["bank_sync_status"] as String?, lastSync: row["last_sync"] as String?)
            }
        }
        var status: [String: OracleValue] = [:]
        var lastSync: [String: OracleValue] = [:]
        for account in accounts {
            let id = try OracleJSON.string(account, "id")
            let row = rows.first { $0.id == id }
            status[id] = row?.status.map(OracleValue.string) ?? .null
            lastSync[id] = .string(row?.lastSync == seeded ? "kept" : row?.lastSync == nil ? "none" : "stamped")
        }
        var result: [String: OracleValue] = [
            "status": .object(status), "lastSync": .object(lastSync), "ledger": .null, "balances": .null
        ]
        if accounts.contains(where: { $0["investment"] as? Bool == true || $0["transfer"] as? Bool == true }) {
            let (ledger, balances) = try await queue.read { db in
                let ledger = try Row.fetchAll(db, sql: """
                    SELECT acct, amount, financial_id, transferred_id IS NOT NULL AS paired,
                    CASE WHEN description LIKE 'to-%' THEN description END AS transferPayee, CASE WHEN category = 'coffee' THEN category END AS category
                    FROM transactions WHERE tombstone = 0 ORDER BY acct, amount, paired
                    """)
                let balances = try Row.fetchAll(db, sql: "SELECT id, balance_current FROM accounts ORDER BY id")
                func record(_ row: Row) -> OracleValue {
                    .object(Dictionary(uniqueKeysWithValues: row.map { ($0.0, OracleValue.databaseValue($0.1)) }))
                }
                return (ledger.map(record), balances.map(record))
            }
            result["ledger"] = .array(ledger)
            result["balances"] = .array(balances)
        }
        return .object(result)
    }

    // MARK: Display

    /// The reason a stored status gives, as a class both clients share. Actual's is the
    /// `getFailedSyncError` type; Actualist's is the text the Bank Sync screen shows.
    private static let actualReasonClasses: [String: String] = [
        "ACCOUNT_NEEDS_ATTENTION": "attention", "INVALID_ACCESS_TOKEN": "reauth", "ITEM_ERROR": "reauth",
        "RATE_LIMIT_EXCEEDED": "rate-limit", "TIMED_OUT": "timed-out", "SERVER_DOWN": "server-down",
        "ACCOUNT_MISSING": "account-missing", "NOT_CONFIGURED": "not-configured",
        "GOCARDLESS_NOT_CONFIGURED": "not-configured", "SYNC_ERROR": "generic",
    ]
    private static let actualistTextClasses: [String: String] = [
        "Needs attention": "attention", "Reconnect required": "reauth", "Reconnect in Actual web app": "reauth",
        "Rate limited": "rate-limit", "Timed out": "timed-out", "Server couldn’t be reached": "server-down",
        "Account missing at bank": "account-missing",
        "Not set up on server": "not-configured", "Failed": "generic",
    ]

    static func expectedDisplay(_ entry: [String: Any]) throws -> OracleValue {
        let failed = entry["failed"] as? Bool == true
        let reason = try OracleJSON.object(entry["reason"], "reason")
        let type = try OracleJSON.string(reason, "type")
        guard let reasonClass = actualReasonClasses[type] else {
            throw OracleReplayError.malformedFixture("no class for reason type \(type)")
        }
        return .object([
            "needsAttention": .string(failed ? "yes" : "no"),
            "reason": .string(failed ? reasonClass : "none"),
        ])
    }

    static func actualDisplay(_ entry: [String: Any]) throws -> OracleValue {
        let status = entry["status"] as? String
        let source = entry["source"] as? String
        let linked = entry["linked"] as? Bool == true
        let account = ActualAccount(
            id: "account", name: "Synthetic", offbudget: false, closed: false,
            bankSyncLinked: linked, bankSyncStatus: status
        )
        // The Bank Sync screen lists an account's status only for a linked account.
        let text = BankSyncCopy.statusText(
            durableStatus: linked ? status : nil, provider: BankSyncProviderKind(syncSource: source)
        )
        let reasonClass = try text.map { text in
            try actualistTextClasses[text].unwrap(or: OracleReplayError.malformedFixture("no class for \(text)"))
        }
        return .object([
            "needsAttention": .string(account.bankSyncState == .failed ? "yes" : "no"),
            "reason": .string(reasonClass ?? "none"),
        ])
    }
}

private extension Optional {
    func unwrap<Failure: Error>(or error: @autoclosure () -> Failure) throws -> Wrapped {
        guard let value = self else { throw error() }
        return value
    }
}
