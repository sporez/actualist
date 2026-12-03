import Foundation
import GRDB
@testable import Actualist

/// Replays the running balance contract (Actual's mobile account page, `parseTransactionTableColumns`
/// and the two web clients' reading and writing of the running balance preferences) through
/// Actualist's production types. Sources, cases and the limits of each producer:
/// `scripts/running-balance-parity/README.md`.
@MainActor
enum RunningBalancesOracleReplay {
    static let domain = "RunningBalances"
    static let fileName = "running-balance-contract.json"
    static let manifestName = "running-balance-manifest.json"
    private static let budgetID = "budget"

    /// One producer's answer, keyed under its raw value in the compared object.
    enum Producer: String {
        // Balance cases.
        case numeric, projection
        // Parse cases.
        case columns
        // Preference cases.
        case isShownDesktop, isShownMobile, desktopToggleWrites, mobileToggleWrites, storeDesktopToggle,
             storeMobileToggle
    }

    static func cases() throws -> OracleFixtureCases {
        try OracleFixtureCases(domain: domain, fileName: fileName, outputKey: "kind")
    }

    private static var accountID: String {
        get throws {
            guard let id = try cases().syntheticData["accountID"] as? String else {
                throw OracleReplayError.malformedFixture("syntheticData has no accountID")
            }
            return id
        }
    }

    // MARK: Expected

    /// What Actual's code recorded, in the shape each producer is compared in.
    static func expected(_ entry: [String: Any]) throws -> OracleValue {
        switch try OracleJSON.string(entry, "kind") {
        case "balance":
            let balances = try balancePairs(entry)
            let shown = entry["shown"] as? Bool == true
            return .object([
                Producer.numeric.rawValue: .object(shown ? balances.mapValues { .number(Double($0)) } : [:]),
                Producer.projection.rawValue: .object([
                    "shown": flag(shown),
                    "texts": .object(balances.mapValues { .string(BudgetCurrency.usd.formatted($0)) }),
                ]),
            ])
        case "parse":
            return .object([Producer.columns.rawValue: try columnList(entry["columns"])])
        case "preference":
            let desktop = try OracleJSON.object(entry["desktop"], "desktop")
            let mobile = try OracleJSON.object(entry["mobile"], "mobile")
            let desktopWrites = try writes(desktop["saves"])
            let mobileWrites = try writes(mobile["saves"])
            return .object([
                Producer.isShownDesktop.rawValue: flag(desktop["showBalances"] as? Bool == true),
                Producer.isShownMobile.rawValue: flag(mobile["showBalances"] as? Bool == true),
                Producer.desktopToggleWrites.rawValue: desktopWrites,
                Producer.mobileToggleWrites.rawValue: mobileWrites,
                Producer.storeDesktopToggle.rawValue: desktopWrites,
                Producer.storeMobileToggle.rawValue: mobileWrites,
            ])
        default:
            throw OracleReplayError.malformedFixture("unknown case kind in \(try OracleJSON.string(entry, "id"))")
        }
    }

    private static func flag(_ value: Bool) -> OracleValue {
        .number(value ? 1 : 0)
    }

    /// The balance each row the page listed received, by row id.
    private static func balancePairs(_ entry: [String: Any]) throws -> [String: Int] {
        guard let pairs = entry["balances"] as? [[Any]] else {
            throw OracleReplayError.malformedFixture("balances is not a pair list")
        }
        return try Dictionary(uniqueKeysWithValues: pairs.map { pair in
            guard pair.count == 2, let id = pair[0] as? String, let balance = OracleJSON.int(pair[1]) else {
                throw OracleReplayError.malformedFixture("balances holds a malformed pair")
            }
            return (id, balance)
        })
    }

    private static func columnList(_ value: Any?) throws -> OracleValue {
        .array(try OracleJSON.objects(value, "columns").map { column in
            .object([
                "id": .string(try OracleJSON.string(column, "id")),
                "hidden": flag(column["hidden"] as? Bool == true),
            ])
        })
    }

    /// `preferences/save` calls as an object of preference id to saved text.
    private static func writes(_ value: Any?) throws -> OracleValue {
        guard let saves = value as? [[Any]] else { throw OracleReplayError.malformedFixture("saves is not a pair list") }
        return .object(try Dictionary(uniqueKeysWithValues: saves.map { pair in
            guard pair.count == 2, let id = pair[0] as? String, let text = pair[1] as? String else {
                throw OracleReplayError.malformedFixture("saves holds a malformed pair")
            }
            return (id, OracleValue.string(text))
        }))
    }

    // MARK: Replay

    static func replay(_ entry: [String: Any]) async throws -> OracleValue {
        switch try OracleJSON.string(entry, "kind") {
        case "balance":
            return try balances(entry)
        case "parse":
            let mark = entry["byteOrderMark"] as? Bool == true ? "\u{FEFF}" : ""
            let raw = (entry["raw"] as? String).map { mark + $0 }
            return .object([Producer.columns.rawValue: .array(RunningBalancePreference.parseColumns(raw).map { column in
                .object(["id": .string(column.id), "hidden": flag(column.hidden)])
            })])
        case "preference":
            return try await preference(entry)
        default:
            throw OracleReplayError.malformedFixture("unknown case kind in \(try OracleJSON.string(entry, "id"))")
        }
    }

    // MARK: Balances

    /// The account feed as the page held it after the case's loads (and search): the top-level rows the
    /// page listed, each with its split children, behind the feed's own gate.
    private static func balances(_ entry: [String: Any]) throws -> OracleValue {
        let account = try ActualAccount(id: accountID, name: "Checking", offbudget: false, closed: false)
        let search = entry["search"] as? Bool == true
        let listed = Set(entry["displayed"] as? [String] ?? [])
        let rows = try transactions(entry, listed: listed)
        let setting = RunningBalancePreference.isShown(
            RunningBalancePreference.Values(showBalances: entry["preference"] as? String)
        )
        // Actual starts from zero when the account's balance cell has no value; the database read
        // behind `LoadedAccountTransactions.balance` answers zero for an account without rows.
        let startingBalance = OracleJSON.int(entry["startingBalance"]) ?? 0
        let query = search ? TransactionFeedQuery(text: "payee") : TransactionFeedQuery()
        let page = LoadedAccountTransactions(
            transactions: rows, balance: startingBalance, categoryNames: [:], payeeNames: [:],
            transferPayeeIDs: [], reachedEnd: true,
            queryMetadata: TransactionQueryPageMetadata(
                totalMatchCount: rows.count, querySignature: query.signature,
                matchingTransactionIDs: [], contributingTransactionIDs: [], attachedContextTransactionIDs: []),
            runningBalanceSetting: setting
        )
        let state = AccountTransactionFeedProjection(
            scope: .account(account), loaded: page, activePage: page, statusFilter: .all,
            query: search ? "payee" : "", pendingNewTransactionIDs: [], privacyModeEnabled: false
        ).displayState

        // The sequence on its own, which the feed's gate sits in front of.
        let sequence = AccountRunningBalances(rows: rows, startingBalance: startingBalance)
        var numeric: [String: OracleValue] = [:]
        if state.showsRunningBalances {
            for row in rows { sequence.balance(forRowID: row.rowID).map { numeric[row.rowID] = .number(Double($0)) } }
        }
        var texts: [String: OracleValue] = [:]
        for row in state.groups.flatMap(\.rows) {
            if let text = row.runningBalanceText { texts[row.id] = .string(text) }
        }
        return .object([
            Producer.numeric.rawValue: .object(numeric),
            Producer.projection.rawValue: .object(["shown": flag(state.showsRunningBalances), "texts": .object(texts)]),
        ])
    }

    private static func transactions(_ entry: [String: Any], listed: Set<String>) throws -> [ActualTransaction] {
        let all = try OracleJSON.objects(entry["transactions"], "transactions")
        var children: [String: [ActualTransaction]] = [:]
        for row in all where row["is_child"] as? Bool == true {
            if let parent = row["parent_id"] as? String { children[parent, default: []].append(try transaction(row)) }
        }
        return try all.filter { row in
            row["is_child"] as? Bool != true && listed.contains(row["id"] as? String ?? "")
        }.map { row in
            try transaction(row, children: children[row["id"] as? String ?? ""] ?? [])
        }
    }

    private static func transaction(_ row: [String: Any], children: [ActualTransaction] = []) throws -> ActualTransaction {
        ActualTransaction(
            id: try OracleJSON.string(row, "id"), account: try accountID, date: try OracleJSON.string(row, "date"),
            amount: OracleJSON.int(row["amount"]), payee: nil, payeeName: nil, importedPayee: nil, category: nil,
            notes: nil, cleared: .bool(row["cleared"] as? Bool == true), reconciled: row["reconciled"] as? Bool == true,
            subtransactions: children, isParent: row["is_parent"] as? Bool == true,
            isChild: row["is_child"] as? Bool == true, parentID: row["parent_id"] as? String
        )
    }

    // MARK: Preferences

    private static func preference(_ entry: [String: Any]) async throws -> OracleValue {
        let id = try accountID
        let stored = try OracleJSON.object(entry["stored"], "stored")
        var preferences: [String: String] = [:]
        if let text = stored["view"] as? String { preferences[SyncedPreferenceKey.transactionTableColumns(accountID: id).id] = text }
        if let text = stored["global"] as? String { preferences[SyncedPreferenceKey.transactionTableColumns.id] = text }
        if let text = stored["legacy"] as? String { preferences[SyncedPreferenceKey.showBalances(accountID: id).id] = text }
        let current = RunningBalancePreference.values(preferences, accountID: id)
        let shown = RunningBalancePreference.isShown(current)

        // The enabled state each client's toggle moves to, which the oracle recorded.
        let desktopTarget = (try OracleJSON.object(entry["desktop"], "desktop"))["toggledToShown"] as? Bool == true
        let mobileTarget = (try OracleJSON.object(entry["mobile"], "mobile"))["toggledToShown"] as? Bool == true
        return .object([
            Producer.isShownDesktop.rawValue: flag(shown),
            Producer.isShownMobile.rawValue: flag(shown),
            Producer.desktopToggleWrites.rawValue: pairs(RunningBalancePreference.writes(
                enabled: desktopTarget, accountID: id, current: current)),
            Producer.mobileToggleWrites.rawValue: pairs(RunningBalancePreference.writes(
                enabled: mobileTarget, accountID: id, current: current)),
            Producer.storeDesktopToggle.rawValue: try await storedChange(preferences, enabled: desktopTarget, accountID: id),
            Producer.storeMobileToggle.rawValue: try await storedChange(preferences, enabled: mobileTarget, accountID: id),
        ])
    }

    private static func pairs(_ writes: [(key: SyncedPreferenceKey, value: String)]) -> OracleValue {
        .object(Dictionary(writes.map { ($0.key.id, OracleValue.string($0.value)) }, uniquingKeysWith: { $1 }))
    }

    /// Seeds the preferences into a starter-schema budget, presses the toggle through
    /// `TransactionWorkflows.setShowsRunningBalance`, and reads back the rows that are new or changed.
    private static func storedChange(
        _ preferences: [String: String], enabled: Bool, accountID: String
    ) async throws -> OracleValue {
        let permit = await OracleReplayGate.shared.acquire()
        defer { permit.release() }
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "RunningBalanceOracleReplay-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let database = try await OracleReplayDatabase.starter(at: directory.appending(path: "db.sqlite"), localNodeID: "node1")
        let queue = await database.queue
        try await queue.write { db in
            try db.execute(sql: "DELETE FROM preferences")
            for (key, value) in preferences {
                try db.execute(sql: "INSERT INTO preferences (id, value) VALUES (?, ?)", arguments: [key, value])
            }
        }
        let store = LocalFirstActualStore(
            keychain: KeychainStore(service: UUID().uuidString, account: "token", backend: FakeKeychainBackend())
        )
        store.openedBudgetID = budgetID
        store.database = database
        try await store.transactions.setShowsRunningBalance(budgetID: budgetID, accountID: accountID, enabled: enabled)

        let after: [String: String] = try await queue.read { db in
            Dictionary(uniqueKeysWithValues: try Row.fetchAll(db, sql: "SELECT id, value FROM preferences").compactMap { row in
                (row["id"] as String?).flatMap { id in (row["value"] as String?).map { (id, $0) } }
            })
        }
        var changed: [String: OracleValue] = [:]
        for (key, value) in after where preferences[key] != value { changed[key] = .string(value) }
        return .object(changed)
    }
}
