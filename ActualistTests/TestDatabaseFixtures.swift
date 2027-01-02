import Foundation
import GRDB
import Synchronization
@testable import Actualist

/// Bounds how many fixture builds and oracle replay cases create and write
/// their throwaway budget database at once. Swift Testing starts every argument
/// of a parameterized test together; each case creates a database file and
/// suspends on its own GRDB queue, so hundreds of cases otherwise write to disk
/// at the same time. A sampled full run showed about 470 threads, most in
/// `pwrite`, inside `BankSyncOracleReplay.seed` and `RuleOracleReplay.seed`.
/// Every other test in the host stalled behind that I/O until a time-limited
/// test expired and the host was replaced, dropping the tests still running in
/// it.
///
/// Waiting callers suspend without holding a thread. A permit is always
/// released by its holder's `defer`, so a waiter cannot be stranded;
/// cancellation while waiting is not observed, because the wait ends when any
/// running holder ends. A holder never acquires a second permit.
///
/// Three instances, never shared. `shared` is for oracle replay cases, which hold
/// a permit for the whole case (tens of seconds under load). `fileInstall` is
/// for the store builders' short file preparation. A builder waiting on `shared`
/// queued behind hundreds of replay cases and a hand test hit its own time limit.
/// `storeOpen` is for the builders' store opens, which return to the main actor
/// several times, and is taken only after `fileInstall` is released.
final class TestFixtureGate: Sendable {
    static let shared = TestFixtureGate(limit: 4)
    static let fileInstall = TestFixtureGate(limit: 4)
    static let storeOpen = TestFixtureGate(limit: 4)

    /// Release exactly once, from a `defer` right after `acquire()`.
    struct Permit {
        fileprivate let gate: TestFixtureGate

        func release() {
            gate.release()
        }
    }

    private struct State {
        var available: Int
        var waiters: [CheckedContinuation<Void, Never>] = []
    }

    private let state: Mutex<State>

    init(limit: Int) {
        state = Mutex(State(available: limit))
    }

    func acquire() async -> Permit {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let granted = state.withLock { state -> Bool in
                guard state.available > 0 else {
                    state.waiters.append(continuation)
                    return false
                }
                state.available -= 1
                return true
            }
            if granted { continuation.resume() }
        }
        return Permit(gate: self)
    }

    private func release() {
        let next = state.withLock { state -> CheckedContinuation<Void, Never>? in
            guard !state.waiters.isEmpty else {
                state.available += 1
                return nil
            }
            return state.waiters.removeFirst()
        }
        next?.resume()
    }
}

/// The one owner of throwaway test databases. Building a SQLite file (DDL,
/// fsync, pwrite) on the main thread blocked every `@MainActor` test in the
/// host: a full run's main thread was busy about half the time, mostly in
/// fixture builders. This type builds each base schema once per process into a
/// closed, read-only template file and hands every test a clone of it
/// (`copyItem` clones on APFS, so it is a metadata operation). Production
/// opens databases off the main actor through `BudgetDatabase.open`; the
/// `openedDatabase`/`starter` entry points here do the same for tests.
///
/// Templates hold the raw, pre-compatibility schema, so a test's extra SQL still
/// runs before the compatibility passes of the open, exactly as before.
/// Templates are never opened for writing and never contain a Keychain or other
/// per-test state.
enum TestDatabaseFixtures {
    /// A template that has the transaction columns every builder guarantees
    /// ("ready") is used when a test adds no SQL; otherwise the clone of the
    /// "raw" variant gets the test's SQL first and the columns after it, in the
    /// order the builders always used.
    private enum TemplateKey: Hashable {
        case ledgerRaw
        case ledgerReady
        case writableStoreRaw
        case writableStoreReady
        case newBudgetStarter
    }

    private struct Counters {
        var templatesBuilt = 0
        var clones = 0
        var opens = 0
        var storeBundles = 0
        var mainMilliseconds = 0.0
        var mainMillisecondsByFile: [String: Double] = [:]
    }

    private static let templates = Mutex<[TemplateKey: URL]>([:])
    private static let counters = Mutex<Counters>(Counters())
    private static let atexitRegistered = Mutex(false)

    // MARK: Entry points

    /// A clone of the minimal ledger schema (one account, category, budget row
    /// and transaction) with `extraSQL` applied, then the transaction columns
    /// (`error`, `reconciled`, `sort_order`) added if the SQL did not create
    /// them. Synchronous: a clone is a directory and a file copy.
    static func makeLedgerFixture(extraSQL: String = "", file: String = #fileID) throws -> URL {
        try onMain(file: file) {
            try makeClone(
                raw: .ledgerRaw,
                ready: .ledgerReady,
                extraSQL: extraSQL,
                at: freshDatabaseURL()
            )
        }
    }

    /// The writable-store fixture the store builders use (payees, extra
    /// categories and accounts, template goals) cloned to `destination`, with
    /// `additionalSQL` applied before the transaction columns. Callable off the
    /// main actor.
    static func makeWritableStoreDatabase(additionalSQL: String = "", at destination: URL) throws {
        _ = try makeClone(
            raw: .writableStoreRaw,
            ready: .writableStoreReady,
            extraSQL: additionalSQL,
            at: destination
        )
    }

    /// Installs the writable-store database and the budget metadata a
    /// `LocalFirstActualStore.openCachedBudget` expects for `fileID`: the file
    /// system work of a store fixture, off the main actor, behind the short-held
    /// `fileInstall` gate (never the oracle replay gate).
    @concurrent
    static func installWritableStoreFiles(
        fileManager: BudgetFileManager,
        fileID: String,
        metadata: LocalFirstBudgetMetadata,
        additionalSQL: String
    ) async throws {
        let permit = await TestFixtureGate.fileInstall.acquire()
        defer { permit.release() }
        let budgetDirectory = try fileManager.budgetDirectory(fileID: fileID)
        try FileManager.default.createDirectory(at: budgetDirectory, withIntermediateDirectories: true)
        try makeWritableStoreDatabase(
            additionalSQL: additionalSQL,
            at: fileManager.databaseURL(fileID: fileID)
        )
        try JSONEncoder.actual.encode(metadata).write(to: fileManager.metadataURL(fileID: fileID))
    }

    /// Opens a database file off the main actor, as production does: the
    /// compatibility passes of `BudgetDatabase.init` run on a background thread,
    /// behind the short-held `fileInstall` gate. Use it instead of
    /// `BudgetDatabase(databaseURL:)` in a test. Oracle replay code, which holds
    /// a `TestFixtureGate.shared` permit already, opens through `starter` or
    /// `OracleReplayDatabase.open` and never takes this gate.
    @concurrent
    static func openedDatabase(
        at url: URL,
        localNodeID: String? = nil,
        beforeBudgetDataMutation: @escaping @Sendable () throws -> Void = {}
    ) async throws -> BudgetDatabase {
        let permit = await TestFixtureGate.fileInstall.acquire()
        defer { permit.release() }
        return try openUngated(
            at: url,
            localNodeID: localNodeID,
            beforeBudgetDataMutation: beforeBudgetDataMutation
        )
    }

    /// For oracle replay cases, which already hold a `TestFixtureGate.shared`
    /// permit; never takes a gate.
    static func openedForReplay(at url: URL, localNodeID: String?) throws -> BudgetDatabase {
        try openUngated(at: url, localNodeID: localNodeID)
    }

    private static func openUngated(
        at url: URL,
        localNodeID: String?,
        beforeBudgetDataMutation: @escaping @Sendable () throws -> Void = {}
    ) throws -> BudgetDatabase {
        recordOpen()
        return try BudgetDatabase(
            databaseURL: url,
            localNodeID: localNodeID,
            beforeBudgetDataMutation: beforeBudgetDataMutation
        )
    }

    /// A new-budget starter database (schema, seed rows, compatibility passes)
    /// at `url`, opened off the main actor. The starter is built once per
    /// process and cloned.
    @concurrent
    static func starter(at url: URL, localNodeID: String) async throws -> BudgetDatabase {
        let template = try templateURL(.newBudgetStarter)
        try clone(template, to: url)
        return try openUngated(at: url, localNodeID: localNodeID)
    }

    /// Records main-thread time of a synchronous fixture step (store
    /// construction in a builder) under `file`, so the end-of-run summary can
    /// rank what is left on the main thread.
    static func onMain<T>(file: String, _ body: () throws -> T) rethrows -> T {
        guard Thread.isMainThread else { return try body() }
        registerSummaryAtExit()
        let start = ContinuousClock.now
        defer {
            let elapsed = start.duration(to: .now)
            let ms = Double(elapsed.components.seconds) * 1000 + Double(elapsed.components.attoseconds) / 1e15
            counters.withLock {
                $0.mainMilliseconds += ms
                $0.mainMillisecondsByFile[file, default: 0] += ms
            }
        }
        return try body()
    }

    static func recordStoreBundle() {
        registerSummaryAtExit()
        counters.withLock { $0.storeBundles += 1 }
    }

    // MARK: Cloning

    private static func recordOpen() {
        registerSummaryAtExit()
        counters.withLock { $0.opens += 1 }
    }

    private static func freshDatabaseURL() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "ActualistTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory.appending(path: "db.sqlite")
    }

    @discardableResult
    private static func makeClone(
        raw: TemplateKey,
        ready: TemplateKey,
        extraSQL: String,
        at url: URL
    ) throws -> URL {
        if extraSQL.isEmpty {
            try clone(templateURL(ready), to: url)
            return url
        }
        try clone(templateURL(raw), to: url)
        let queue = try DatabaseQueue(path: url.path)
        try queue.write { db in
            try db.execute(sql: extraSQL)
            try addTransactionColumns(db)
        }
        return url
    }

    private static func clone(_ template: URL, to url: URL) throws {
        try FileManager.default.copyItem(at: template, to: url)
        // Templates are read-only so a stray write cannot change what every
        // later test clones; a clone is an ordinary writable file.
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path)
        counters.withLock { $0.clones += 1 }
    }

    // MARK: Templates

    private static func templateURL(_ key: TemplateKey) throws -> URL {
        try templates.withLock { built in
            if let url = built[key] { return url }
            let url = try buildTemplate(key)
            built[key] = url
            counters.withLock { $0.templatesBuilt += 1 }
            return url
        }
    }

    private static let templateRoot = FileManager.default.temporaryDirectory
        .appending(path: "ActualistTestTemplates-\(getpid())", directoryHint: .isDirectory)

    private static func buildTemplate(_ key: TemplateKey) throws -> URL {
        try FileManager.default.createDirectory(at: templateRoot, withIntermediateDirectories: true)
        let url = templateRoot.appending(path: "\(key).sqlite")
        switch key {
        case .ledgerRaw, .ledgerReady, .writableStoreRaw, .writableStoreReady:
            let queue = try DatabaseQueue(path: url.path)
            try queue.write { db in
                try db.execute(sql: ledgerSQL)
                if key == .writableStoreRaw || key == .writableStoreReady {
                    try db.execute(sql: writableStoreSQL)
                }
                if key == .ledgerReady || key == .writableStoreReady {
                    try addTransactionColumns(db)
                }
            }
        case .newBudgetStarter:
            // The starter's own builder seeds and opens it; opening runs the
            // compatibility passes, so this template is post-compatibility.
            _ = try NewBudgetSeedSQL.makeNewBudgetStarterDatabase(at: url)
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: url.path)
        return url
    }

    private static func addTransactionColumns(_ db: Database) throws {
        try addTransactionColumnIfNeeded("error", type: "TEXT", db: db)
        try addTransactionColumnIfNeeded("reconciled", type: "INTEGER", db: db)
        try addTransactionColumnIfNeeded("sort_order", type: "REAL", db: db)
    }

    private static func addTransactionColumnIfNeeded(_ name: String, type: String, db: Database) throws {
        let columns = try Set(Row.fetchAll(db, sql: "PRAGMA table_info(transactions)").compactMap { row in
            row["name"] as String?
        })
        guard !columns.contains(name) else { return }
        try db.execute(sql: "ALTER TABLE transactions ADD COLUMN \(name) \(type)")
    }

    // MARK: Summary

    private static func registerSummaryAtExit() {
        let first = atexitRegistered.withLock { registered -> Bool in
            if registered { return false }
            registered = true
            return true
        }
        guard first else { return }
        atexit {
            let c = TestDatabaseFixtures.counters.withLock { $0 }
            let top = c.mainMillisecondsByFile.sorted { $0.value > $1.value }.prefix(10)
                .map { "\($0.key)=\(Int($0.value))" }.joined(separator: ",")
            let line = "FIXTURE-STATS main_ms=\(Int(c.mainMilliseconds)) bundles=\(c.storeBundles) clones=\(c.clones) "
                + "opens=\(c.opens) templates=\(c.templatesBuilt) "
                + "main_constructions=\(BudgetDatabase.debugMainThreadConstructionPaths.withLock { $0.count }) "
                + "top_main_ms=[\(top)]\n"
            FileHandle.standardError.write(Data(line.utf8))
            // The host's stderr does not reach the runner's log. A run that
            // wants the summary sets TEST_RUNNER_ACTUALIST_FIXTURE_STATS_FILE
            // (xcodebuild passes it to the host without the prefix).
            if let path = ProcessInfo.processInfo.environment["ACTUALIST_FIXTURE_STATS_FILE"] {
                if !FileManager.default.fileExists(atPath: path) {
                    FileManager.default.createFile(atPath: path, contents: nil)
                }
                if let handle = FileHandle(forWritingAtPath: path) {
                    _ = try? handle.seekToEnd()
                    try? handle.write(contentsOf: Data("pid=\(getpid()) \(line)".utf8))
                    try? handle.close()
                }
            }
        }
    }

    // MARK: Base schemas

    /// The `rules` table with the stage and join columns that rule reads and writes use.
    static let fullRulesTableSQL = """
        CREATE TABLE rules (
            id TEXT PRIMARY KEY,
            stage TEXT,
            conditions TEXT,
            actions TEXT,
            conditions_op TEXT DEFAULT 'and',
            tombstone INTEGER DEFAULT 0
        );
        """

    /// The reduced `rules` table of a budget without stage or join columns.
    static let minimalRulesTableSQL = """
        CREATE TABLE rules (
            id TEXT PRIMARY KEY,
            conditions TEXT,
            actions TEXT,
            tombstone INTEGER
        );
        """

    private static let ledgerSQL = """
        CREATE TABLE accounts (
            id TEXT PRIMARY KEY,
            name TEXT NOT NULL,
            offbudget INTEGER,
            closed INTEGER,
            tombstone INTEGER,
            sort_order INTEGER
        );
        CREATE TABLE category_groups (
            id TEXT PRIMARY KEY,
            name TEXT NOT NULL,
            is_income INTEGER,
            hidden INTEGER,
            tombstone INTEGER,
            sort_order INTEGER
        );
        CREATE TABLE categories (
            id TEXT PRIMARY KEY,
            name TEXT NOT NULL,
            cat_group TEXT,
            is_income INTEGER,
            hidden INTEGER,
            tombstone INTEGER,
            sort_order INTEGER
        );
        CREATE TABLE zero_budgets (
            month INTEGER,
            category TEXT,
            amount INTEGER,
            carryover INTEGER
        );
        CREATE TABLE transactions (
            id TEXT PRIMARY KEY,
            acct TEXT,
            date INTEGER,
            amount INTEGER,
            category TEXT,
            tombstone INTEGER DEFAULT 0,
            parent_id TEXT,
            is_parent INTEGER DEFAULT 0
        );
        CREATE TABLE category_mapping (
            id TEXT PRIMARY KEY,
            transferId TEXT
        );
        CREATE TABLE messages_crdt (
            timestamp TEXT,
            dataset TEXT,
            row TEXT,
            column TEXT,
            value TEXT
        );
        INSERT INTO accounts VALUES ('checking', 'Checking', 0, 0, 0, 1);
        INSERT INTO category_groups VALUES ('group', 'Everyday', 0, 0, 0, 1);
        INSERT INTO categories VALUES ('groceries', 'Groceries', 'group', 0, 0, 0, 1);
        INSERT INTO category_mapping VALUES ('groceries', 'groceries');
        INSERT INTO zero_budgets VALUES (202607, 'groceries', 50000, 1);
        INSERT INTO transactions VALUES ('txn', 'checking', 20260703, -12345, 'groceries', 0, NULL, 0);
        """

    /// Applied after `ledgerSQL`; what `makeOpenedWritableStoreBundle` has
    /// always added before the test's own `additionalFixtureSQL`.
    private static let writableStoreSQL = """
        ALTER TABLE transactions ADD COLUMN description TEXT;
        ALTER TABLE transactions ADD COLUMN notes TEXT;
        ALTER TABLE transactions ADD COLUMN cleared INTEGER;
        ALTER TABLE transactions ADD COLUMN transferred_id TEXT;
        ALTER TABLE transactions ADD COLUMN isChild INTEGER DEFAULT 0;
        CREATE TABLE payees (id TEXT PRIMARY KEY, name TEXT, transfer_acct TEXT, tombstone INTEGER);
        CREATE TABLE payee_mapping (id TEXT PRIMARY KEY, targetId TEXT);
        INSERT INTO payees VALUES ('coffee', 'Coffee Shop', NULL, 0);
        INSERT INTO payee_mapping VALUES ('coffee', 'coffee');
        INSERT INTO categories VALUES ('utilities', 'Utilities', 'group', 0, 0, 0, 2);
        INSERT INTO category_mapping VALUES ('utilities', 'utilities');
        INSERT INTO zero_budgets VALUES (202607, 'utilities', 0, 0);
        INSERT INTO accounts VALUES ('credit', 'Credit Card', 0, 0, 0, 2);
        INSERT INTO accounts VALUES ('savings', 'Savings', 0, 0, 0, 3);
        INSERT INTO accounts VALUES ('tracking', 'Tracking', 1, 0, 0, 4);
        INSERT INTO payees VALUES ('xfer-checking', '', 'checking', 0);
        INSERT INTO payees VALUES ('xfer-credit', '', 'credit', 0);
        INSERT INTO payees VALUES ('xfer-savings', '', 'savings', 0);
        INSERT INTO payees VALUES ('xfer-tracking', '', 'tracking', 0);
        INSERT INTO payee_mapping VALUES ('xfer-checking', 'xfer-checking');
        INSERT INTO payee_mapping VALUES ('xfer-credit', 'xfer-credit');
        INSERT INTO payee_mapping VALUES ('xfer-savings', 'xfer-savings');
        INSERT INTO payee_mapping VALUES ('xfer-tracking', 'xfer-tracking');
        ALTER TABLE categories ADD COLUMN goal_def TEXT;
        UPDATE categories SET goal_def = '[{"type":"simple","monthly":700,"limit":null,"priority":0,"directive":"template"}]' WHERE id = 'groceries';
        UPDATE categories SET goal_def = '[{"type":"simple","monthly":300,"limit":null,"priority":0,"directive":"template"}]' WHERE id = 'utilities';
        INSERT INTO categories (id, name, cat_group, is_income, hidden, tombstone, sort_order, goal_def)
            VALUES ('dining', 'Dining', 'group', 0, 0, 0, 3, '[{"type":"future","priority":0,"directive":"template"}]');
        INSERT INTO category_mapping VALUES ('dining', 'dining');
        INSERT INTO categories (id, name, cat_group, is_income, hidden, tombstone, sort_order, goal_def)
            VALUES ('subscriptions', 'Subscriptions', 'group', 0, 0, 0, 4, '[{"type":"periodic","amount":45,"period":{"amount":1,"period":"month"},"starting":"2026-07-01","limit":null,"priority":0,"directive":"template"}]');
        INSERT INTO category_mapping VALUES ('subscriptions', 'subscriptions');
        INSERT INTO zero_budgets VALUES (202607, 'subscriptions', 0, 0);
        INSERT INTO categories (id, name, cat_group, is_income, hidden, tombstone, sort_order, goal_def)
            VALUES ('copycat', 'Copycat', 'group', 0, 0, 0, 5, '[{"type":"copy","lookBack":1,"limit":null,"priority":0,"directive":"template"}]');
        INSERT INTO category_mapping VALUES ('copycat', 'copycat');
        INSERT INTO zero_budgets VALUES (202607, 'copycat', 0, 0);
        """
}

/// Oracle replay databases: a new-budget starter (or an existing file) opened
/// off the main actor. Replay entry points hold a `TestFixtureGate` permit, so
/// these never acquire one themselves.
enum OracleReplayDatabase {
    @concurrent
    static func starter(at url: URL, localNodeID: String) async throws -> BudgetDatabase {
        try await TestDatabaseFixtures.starter(at: url, localNodeID: localNodeID)
    }

    @concurrent
    static func open(at url: URL, localNodeID: String) async throws -> BudgetDatabase {
        try TestDatabaseFixtures.openedForReplay(at: url, localNodeID: localNodeID)
    }
}
