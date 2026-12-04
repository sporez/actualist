import Foundation
import GRDB
import Testing
@testable import Actualist

/// Phase 1 tests for the currency-safe bank-sync amount helper and the
/// open-time bank-sync schema backfill.
struct BankSyncSupportTests {
    private let usd = BudgetCurrency.usd
    private let jpy = BudgetCurrency.jpy

    // MARK: - Decimal strings → minor units

    @Test func twoDecimalCurrency() {
        #expect(BankSyncAmounts.minorUnits(fromDecimal: "12.34", currency: usd) == 1234)
        #expect(BankSyncAmounts.minorUnits(fromDecimal: "-12.34", currency: usd) == -1234)
        #expect(BankSyncAmounts.minorUnits(fromDecimal: "+0.05", currency: usd) == 5)
        #expect(BankSyncAmounts.minorUnits(fromDecimal: "0", currency: usd) == 0)
        #expect(BankSyncAmounts.minorUnits(fromDecimal: "1234.00", currency: usd) == 123_400)
        #expect(BankSyncAmounts.minorUnits(fromDecimal: " 88.10 ", currency: usd) == 8810)
    }

    /// Actual's `amountToInteger` has two implied decimals whatever the currency.
    @Test func zeroDecimalCurrencyStoresTwoImpliedDecimals() {
        #expect(BankSyncAmounts.minorUnits(fromDecimal: "1234.56", currency: jpy) == 123_456)
        #expect(BankSyncAmounts.minorUnits(fromDecimal: "1234", currency: jpy) == 123_400)
        #expect(BankSyncAmounts.minorUnits(fromDecimal: "-0.4", currency: jpy) == -40)
    }

    @Test func junkIsRejectedNotGuessed() {
        #expect(BankSyncAmounts.minorUnits(fromDecimal: nil, currency: usd) == nil)
        #expect(BankSyncAmounts.minorUnits(fromDecimal: "", currency: usd) == nil)
        #expect(BankSyncAmounts.minorUnits(fromDecimal: "  ", currency: usd) == nil)
        #expect(BankSyncAmounts.minorUnits(fromDecimal: "12abc", currency: usd) == nil)
        #expect(BankSyncAmounts.minorUnits(fromDecimal: "1.2.3", currency: usd) == nil)
        #expect(BankSyncAmounts.minorUnits(fromDecimal: "1,234.56", currency: usd) == nil)
        #expect(BankSyncAmounts.minorUnits(fromDecimal: "1e5", currency: usd) == nil)
        #expect(BankSyncAmounts.minorUnits(fromDecimal: "-", currency: usd) == nil)
        #expect(BankSyncAmounts.minorUnits(fromDecimal: ".50", currency: usd) == nil)
    }

    // MARK: - Download balance evidence

    @Test func balanceDispositionConvertsProviderDecimalsAndPreservesDebtSign() {
        let jpyDownload = download(balance: "1234.56", currency: "JPY")

        #expect(BankSyncBalancePlanning.disposition(
            download: download(balance: "-7495.11", currency: "USD"),
            fallbackRemote: nil,
            currency: usd
        ) == .set(-749_511))
        #expect(BankSyncBalancePlanning.disposition(
            download: jpyDownload,
            fallbackRemote: nil,
            currency: jpy
        ) == .set(123_456))
    }

    /// A server-scaled balance has two implied decimals, so it is right for every budget.
    @Test func balanceDispositionUsesServerScaledBalancesInEveryCurrency() {
        let legacy = BankSyncAccountDownload(
            transactions: [],
            startingBalance: 12_345,
            errorType: nil,
            errorCode: nil
        )

        #expect(BankSyncBalancePlanning.disposition(
            download: legacy,
            fallbackRemote: nil,
            currency: usd
        ) == .set(12_345))
        #expect(BankSyncBalancePlanning.disposition(
            download: legacy,
            fallbackRemote: nil,
            currency: jpy
        ) == .set(12_345))
        #expect(BankSyncBalancePlanning.disposition(
            download: BankSyncAccountDownload(
                transactions: [],
                startingBalance: nil,
                minorUnitBalance: BankSyncMinorUnitBalance(amount: 150_000, currency: "JPY"),
                errorType: nil,
                errorCode: nil
            ),
            fallbackRemote: nil,
            currency: jpy
        ) == .set(150_000))
    }

    @Test func balanceDispositionClearsBadSuccessAndPreservesFailure() {
        let invalid = download(balance: "not-money", currency: "USD")
        let mismatch = download(balance: "12.34", currency: "EUR")
        let failed = BankSyncAccountDownload(
            transactions: [],
            currentBalance: BankSyncDecimalBalance(amount: "12.34", currency: "USD"),
            startingBalance: nil,
            errorType: "provider_error",
            errorCode: "TIMED_OUT"
        )

        #expect(BankSyncBalancePlanning.disposition(
            download: invalid,
            fallbackRemote: nil,
            currency: usd
        ) == .clear)
        #expect(BankSyncBalancePlanning.disposition(
            download: mismatch,
            fallbackRemote: nil,
            currency: usd
        ) == .clear)
        #expect(BankSyncBalancePlanning.disposition(
            download: failed,
            fallbackRemote: nil,
            currency: usd
        ) == .preserve)
    }

    // MARK: - UTC day from UNIX seconds

    @Test func utcDayFromUnixSeconds() {
        #expect(BankSyncAmounts.dayID(fromUnixSeconds: 1_709_253_000) == "20240301")
        #expect(BankSyncAmounts.dayID(fromUnixSeconds: 0) == "19700101")
    }

    // MARK: - 90-day lookback

    @Test func lookbackNeverStartsEarlierThan89DaysAgo() {
        let now = BankSyncAmounts.date(fromDayID: "20260830", timeZone: ActualDateOnly.utc)!
        #expect(BankSyncAmounts.lookbackStartDate(
            oldestLiveTransactionDayID: "20200101",
            now: now,
            timeZone: ActualDateOnly.utc
        ) == "2026-06-02")
    }

    @Test func lookbackUsesNewerOldestTransaction() {
        let now = BankSyncAmounts.date(fromDayID: "20260830", timeZone: ActualDateOnly.utc)!
        #expect(BankSyncAmounts.lookbackStartDate(
            oldestLiveTransactionDayID: "20260801",
            now: now,
            timeZone: ActualDateOnly.utc
        ) == "2026-08-01")
    }

    // MARK: - Schema backfill + find-or-create banks

    @Test func backfillCreatesBanksTableAndLinkColumns() async throws {
        let (_, path, cleanup) = try makeLegacyBudgetDatabase()
        defer { cleanup() }
        let columns = try columnsOfTable("accounts", path: path)
        for column in ["account_id", "account_sync_source", "bank", "balance_current",
                       "balance_available", "balance_limit", "last_sync"] {
            #expect(columns.contains(column), "missing \(column)")
        }
        let banksColumns = try columnsOfTable("banks", path: path)
        for column in ["id", "bank_id", "name"] {
            #expect(banksColumns.contains(column), "missing banks.\(column)")
        }
    }

    @Test func newBankIsCreatedByMessagesNotADirectWrite() async throws {
        let (database, path, cleanup) = try makeLegacyBudgetDatabase()
        defer { cleanup() }
        var builder = LocalFirstSyncMessageBuilder()
        let resolution = try await BankSyncLinkSQL.findOrCreateBank(
            bankID: "firstbank.example",
            name: "First Bank",
            makeID: { "banks_1" },
            builder: &builder,
            in: database
        )
        #expect(resolution.bank == .init(id: "banks_1", bankID: "firstbank.example", name: "First Bank"))
        #expect(resolution.messages.map { [$0.dataset, $0.row, $0.column, $0.serializedValue] } == [
            ["banks", "banks_1", "bank_id", "S:firstbank.example"],
            ["banks", "banks_1", "name", "S:First Bank"]
        ])
        #expect(try bankCount(path: path) == 0)
    }

    @Test func nilBankNameIsSentAsNull() async throws {
        let (database, _, cleanup) = try makeLegacyBudgetDatabase()
        defer { cleanup() }
        var builder = LocalFirstSyncMessageBuilder()
        let resolution = try await BankSyncLinkSQL.findOrCreateBank(
            bankID: "org_9", name: nil, makeID: { "banks_1" }, builder: &builder, in: database
        )
        #expect(resolution.messages.last?.column == "name")
        #expect(resolution.messages.last?.serializedValue == "0:")
    }

    @Test func syncedBankWithSameIDAndNameIsReusedWithoutMessages() async throws {
        let (database, _, cleanup) = try makeLegacyBudgetDatabase { db in
            try insertBank(id: "banks_1", bankID: "firstbank.example", name: "First Bank", synced: true, db: db)
        }
        defer { cleanup() }
        var builder = LocalFirstSyncMessageBuilder()
        let resolution = try await BankSyncLinkSQL.findOrCreateBank(
            bankID: "firstbank.example", name: "First Bank", makeID: { "banks_2" }, builder: &builder, in: database
        )
        #expect(resolution.bank.id == "banks_1")
        #expect(resolution.messages.isEmpty)
    }

    @Test func unsyncedBankFromAnOlderBuildIsReusedAndSent() async throws {
        let (database, _, cleanup) = try makeLegacyBudgetDatabase { db in
            try insertBank(id: "banks_1", bankID: "firstbank.example", name: "First Bank", synced: false, db: db)
        }
        defer { cleanup() }
        var builder = LocalFirstSyncMessageBuilder()
        let resolution = try await BankSyncLinkSQL.findOrCreateBank(
            bankID: "firstbank.example", name: "First Bank", makeID: { "banks_2" }, builder: &builder, in: database
        )
        #expect(resolution.bank.id == "banks_1")
        #expect(resolution.messages.map(\.row) == ["banks_1", "banks_1"])
        #expect(resolution.messages.map(\.column) == ["bank_id", "name"])
    }

    @Test func sameBankIDDifferentNameCreatesDistinctBankRow() async throws {
        let (database, _, cleanup) = try makeLegacyBudgetDatabase { db in
            try insertBank(id: "banks_1", bankID: "firstbank.example", name: "First Bank", synced: true, db: db)
        }
        defer { cleanup() }
        var builder = LocalFirstSyncMessageBuilder()
        let resolution = try await BankSyncLinkSQL.findOrCreateBank(
            bankID: "firstbank.example", name: "First Bank UK", makeID: { "banks_2" }, builder: &builder, in: database
        )
        #expect(resolution.bank.id == "banks_2")
        #expect(resolution.messages.count == 2)
    }

    @Test func sameBankIDNilNamePairsWithNilNameRow() async throws {
        let (database, _, cleanup) = try makeLegacyBudgetDatabase { db in
            try insertBank(id: "banks_1", bankID: "org_9", name: nil, synced: true, db: db)
            try insertBank(id: "banks_named", bankID: "org_9", name: "Named", synced: true, db: db)
        }
        defer { cleanup() }
        var builder = LocalFirstSyncMessageBuilder()
        let resolution = try await BankSyncLinkSQL.findOrCreateBank(
            bankID: "org_9", name: nil, makeID: { "banks_2" }, builder: &builder, in: database
        )
        #expect(resolution.bank.id == "banks_1")
        #expect(resolution.messages.isEmpty)
    }

    // MARK: - Fixtures

    /// A budget with an `accounts` table but no banks table and no link
    /// columns, as an older import would look. The legacy schema is written
    /// before `BudgetDatabase` opens the file so the open-time backfill runs
    /// against it.
    private func columnsOfTable(_ table: String, path: URL) throws -> Set<String> {
        var configuration = Configuration()
        configuration.readonly = true
        let queue = try DatabaseQueue(path: path.path, configuration: configuration)
        defer { try? queue.close() }
        return try queue.read { db in
            Set(try Row.fetchAll(db, sql: "PRAGMA table_info(\(table))")
                .compactMap { $0["name"] as String? })
        }
    }

    /// Seeds a `banks` row, with a stored message behind it when `synced`.
    private func insertBank(id: String, bankID: String, name: String?, synced: Bool, db: Database) throws {
        try db.execute(sql: "CREATE TABLE IF NOT EXISTS banks (id TEXT PRIMARY KEY, bank_id TEXT, name TEXT)")
        try db.execute(sql: """
            CREATE TABLE IF NOT EXISTS messages_crdt (
                id INTEGER PRIMARY KEY, timestamp TEXT NOT NULL UNIQUE, dataset TEXT NOT NULL,
                row TEXT NOT NULL, column TEXT NOT NULL, value BLOB NOT NULL
            )
            """)
        try db.execute(sql: "INSERT INTO banks (id, bank_id, name) VALUES (?, ?, ?)", arguments: [id, bankID, name])
        if synced {
            try db.execute(
                sql: "INSERT INTO messages_crdt (timestamp, dataset, row, column, value) VALUES (?, 'banks', ?, 'bank_id', ?)",
                arguments: ["2026-01-01T00:00:00.000Z-0000-\(id)", id, "S:\(bankID)"]
            )
        }
    }

    private func bankCount(path: URL) throws -> Int {
        let queue = try DatabaseQueue(path: path.path)
        defer { try? queue.close() }
        return try queue.read { db in try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM banks") ?? 0 }
    }

    private func download(balance: String, currency: String) -> BankSyncAccountDownload {
        BankSyncAccountDownload(
            transactions: [],
            currentBalance: BankSyncDecimalBalance(amount: balance, currency: currency),
            startingBalance: nil,
            errorType: nil,
            errorCode: nil
        )
    }

    private func makeLegacyBudgetDatabase(
        seed: (Database) throws -> Void = { _ in }
    ) throws -> (BudgetDatabase, URL, () -> Void) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("actualist-banksync-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("budget.sqlite")

        let legacyQueue = try DatabaseQueue(path: url.path)
        try legacyQueue.write { db in
            try db.execute(sql: "CREATE TABLE accounts (id TEXT PRIMARY KEY, name TEXT)")
            try db.execute(sql: "INSERT INTO accounts (id, name) VALUES ('acct_local', 'Checking')")
            try seed(db)
        }
        try legacyQueue.close()

        let database = try BudgetDatabase(databaseURL: url)
        return (database, url, { try? FileManager.default.removeItem(at: directory) })
    }
}

struct BankSyncSessionCacheTests {
    private let checking = SimpleFINRemoteAccount(
        accountID: "sfin-1",
        name: "Checking",
        balance: "1.00",
        currency: "USD",
        institution: nil,
        orgName: "Bank",
        orgDomain: nil,
        orgID: nil
    )

    @Test func remembersSimpleFINSupportPerServerURL() {
        var cache = BankSyncSessionCache()
        cache.rememberSimpleFINSupport(.configured, for: "https://a.example", fileID: "file-1")
        cache.rememberSimpleFINSupport(.notConfigured, for: "https://b.example", fileID: "file-1")
        #expect(cache.simpleFINSupport(for: "https://a.example", fileID: "file-1") == .configured)
        #expect(cache.simpleFINSupport(for: "https://b.example", fileID: "file-1") == .notConfigured)
        #expect(cache.simpleFINSupport(for: "https://c.example", fileID: "file-1") == nil)
    }

    @Test func keepsSimpleFINSupportAndRemotesPerBudgetOnOneServer() {
        var cache = BankSyncSessionCache()
        cache.rememberSimpleFINSupport(.configured, for: "https://a.example", fileID: "file-1")
        cache.rememberSimpleFINRemoteAccounts([checking], for: "https://a.example", fileID: "file-1")
        cache.rememberSimpleFINSupport(.notConfigured, for: "https://a.example", fileID: "file-2")
        #expect(cache.simpleFINSupport(for: "https://a.example", fileID: "file-1") == .configured)
        #expect(cache.simpleFINRemoteAccounts(for: "https://a.example", fileID: "file-1")?.map(\.accountID) == ["sfin-1"])
        #expect(cache.simpleFINSupport(for: "https://a.example", fileID: "file-2") == .notConfigured)
        #expect(cache.simpleFINRemoteAccounts(for: "https://a.example", fileID: "file-2") == nil)
    }

    @Test func changingSimpleFINSupportClearsThatProvidersRemotes() {
        var cache = BankSyncSessionCache()
        cache.rememberSimpleFINSupport(.configured, for: "https://a.example", fileID: "file-1")
        cache.rememberSimpleFINRemoteAccounts([checking], for: "https://a.example", fileID: "file-1")
        cache.rememberSimpleFINSupport(.configured, for: "https://a.example", fileID: "file-1")
        #expect(cache.simpleFINRemoteAccounts(for: "https://a.example", fileID: "file-1")?.map(\.accountID) == ["sfin-1"])
        cache.rememberSimpleFINSupport(.notConfigured, for: "https://a.example", fileID: "file-1")
        #expect(cache.simpleFINRemoteAccounts(for: "https://a.example", fileID: "file-1") == nil)
    }

    @Test func clearDropsEveryProvider() {
        var cache = BankSyncSessionCache()
        cache.rememberSimpleFINSupport(.configured, for: "https://a.example", fileID: "file-1")
        cache.rememberSimpleFINRemoteAccounts([checking], for: "https://a.example", fileID: "file-1")
        cache.clear()
        #expect(cache.simpleFINSupport(for: "https://a.example", fileID: "file-1") == nil)
        #expect(cache.simpleFINRemoteAccounts(for: "https://a.example", fileID: "file-1") == nil)
    }
}
