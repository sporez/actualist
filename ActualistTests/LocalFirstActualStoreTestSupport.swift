import Foundation
import GRDB
import Testing
import ZIPFoundation
@testable import Actualist

extension LocalFirstActualStoreTests {
    func makeBudgetMonth(
        toBudget: Int,
        groups: [BudgetMonthCategoryGroup] = []
    ) -> BudgetMonth {
        BudgetMonth(
            month: "2026-07",
            incomeAvailable: 0,
            lastMonthOverspent: 0,
            forNextMonth: 0,
            totalBudgeted: 0,
            toBudget: toBudget,
            fromLastMonth: 0,
            totalIncome: 0,
            totalSpent: 0,
            totalBalance: 0,
            categoryGroups: groups
        )
    }

    func makeGroup(
        id: String,
        isIncome: Bool,
        categories: [BudgetMonthCategory]
    ) -> BudgetMonthCategoryGroup {
        BudgetMonthCategoryGroup(
            id: id,
            name: id,
            isIncome: isIncome,
            hidden: false,
            budgeted: 0,
            spent: 0,
            balance: 0,
            categories: categories
        )
    }

    func makeCategory(
        id: String,
        balance: Int,
        hidden: Bool = false
    ) -> BudgetMonthCategory {
        BudgetMonthCategory(
            id: id,
            name: id,
            isIncome: false,
            hidden: hidden,
            groupID: "group",
            budgeted: 0,
            spent: 0,
            balance: balance,
            carryover: false
        )
    }

    func testResourceLimits(
        maximumCompressedBudgetBytes: UInt64 = 1_024,
        maximumExpandedBudgetBytes: UInt64 = 1_024,
        maximumArchiveEntryBytes: UInt64 = 1_024,
        maximumArchiveEntryCount: Int = 10,
        maximumArchivePathDepth: Int = 4,
        maximumSyncResponseBytes: Int = 1_024
    ) -> LocalFirstResourceLimits {
        LocalFirstResourceLimits(
            maximumCompressedBudgetBytes: maximumCompressedBudgetBytes,
            maximumExpandedBudgetBytes: maximumExpandedBudgetBytes,
            maximumArchiveEntryBytes: maximumArchiveEntryBytes,
            maximumArchiveEntryCount: maximumArchiveEntryCount,
            maximumArchivePathDepth: maximumArchivePathDepth,
            minimumFreeDiskReserveBytes: 0,
            maximumSyncResponseBytes: maximumSyncResponseBytes
        )
    }

    func makeArchive(at url: URL, entries: [(String, Data)]) throws {
        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
        let archive = try Archive(url: url, accessMode: .create)
        for (path, data) in entries {
            try archive.addEntry(
                with: path,
                type: .file,
                uncompressedSize: Int64(data.count)
            ) { position, size in
                let start = Int(position)
                let end = min(start + size, data.count)
                return data.subdata(in: start..<end)
            }
        }
    }

    func markBudgetArtifactAsUnhardened(_ url: URL) throws {
        var mutableURL = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = false
        try mutableURL.setResourceValues(values)
        #if os(iOS) && !targetEnvironment(simulator)
        try FileManager.default.setAttributes(
            [.protectionKey: FileProtectionType.none],
            ofItemAtPath: url.path
        )
        #endif
    }

    func expectBudgetArtifactIsHardened(_ url: URL) throws {
        #if os(iOS) && !targetEnvironment(simulator)
        let values = try url.resourceValues(forKeys: [.isExcludedFromBackupKey])
        #expect(values.isExcludedFromBackup == true)
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        #expect(
            attributes[.protectionKey] as? FileProtectionType
                == .completeUntilFirstUserAuthentication
        )
        #else
        // Simulator file metadata is not evidence of effective iOS protection or backup policy.
        #expect(FileManager.default.fileExists(atPath: url.path))
        #endif
    }

    func makeArchiveData(databaseURL: URL) throws -> Data {
        let archiveURL = FileManager.default.temporaryDirectory
            .appending(path: "ActualistReimport-\(UUID().uuidString).zip")
        try makeArchive(
            at: archiveURL,
            entries: [("db.sqlite", try Data(contentsOf: databaseURL))]
        )
        return try Data(contentsOf: archiveURL)
    }

    func testRemoteFile() -> ActualSyncRemoteFile {
        ActualSyncRemoteFile(
            fileID: "file-1",
            groupID: "group-1",
            name: "Budget"
        )
    }

    func testBudgetMetadata() -> LocalFirstBudgetMetadata {
        LocalFirstBudgetMetadata(
            localBudgetID: "file-1",
            cloudFileID: "file-1",
            groupID: "group-1",
            budgetName: "Budget",
            encryptionKeyID: nil,
            nodeID: "node"
        )
    }

    func makeTransaction(
        id: String,
        account: String = "checking",
        category: String?,
        payee: String? = nil,
        date: String = "2026-07-03",
        isParent: Bool = false,
        subtransactions: [ActualTransaction] = []
    ) -> ActualTransaction {
        ActualTransaction(
            id: id,
            account: account,
            date: date,
            amount: -1000,
            payee: payee,
            payeeName: nil,
            importedPayee: nil,
            category: category,
            notes: nil,
            cleared: nil,
            subtransactions: subtransactions,
            isParent: isParent
        )
    }

    func makeStore() -> LocalFirstActualStore {
        LocalFirstActualStore(
            keychain: KeychainStore(
                service: "com.sporez.actualist.tests",
                account: UUID().uuidString
            )
        )
    }

    func makeOpenedWritableStore(
        additionalFixtureSQL: String = ""
    ) async throws -> LocalFirstActualStore {
        try await makeOpenedWritableStoreBundle(
            additionalFixtureSQL: additionalFixtureSQL
        ).store
    }

    func makeAppState(
        for bundle: OpenedWritableStoreBundle,
        notificationAuthorizationRequester: @escaping @MainActor () async throws -> Bool = { true },
        applicationBadgeUpdater: @escaping @MainActor (Int) -> Void = { _ in }
    ) throws -> AppState {
        let defaults = try #require(UserDefaults(suiteName: "ActualistTests.\(UUID().uuidString)"))
        let settingsStore = AppSettingsStore(defaults: defaults)
        settingsStore.save(
            AppSettings(
                localFirstServerURLString: "https://sync.example",
                selectedBudgetID: "group-1",
                selectedBudgetName: "Writable Budget",
                selectedLocalFirstFileID: "file-1",
                selectedLocalFirstGroupID: "group-1"
            )
        )
        return AppState(
            settingsStore: settingsStore,
            keychain: bundle.keychain,
            localFirstStore: bundle.store,
            notificationAuthorizationRequester: notificationAuthorizationRequester,
            applicationBadgeUpdater: applicationBadgeUpdater
        )
    }

    /// A second downloaded budget: a copy of `file-1` under its own file and group IDs.
    func installCachedBudget(
        in bundle: OpenedWritableStoreBundle, fileID: String, groupID: String
    ) throws -> ActualBudget {
        let directory = try bundle.fileManager.budgetDirectory(fileID: fileID)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try FileManager.default.copyItem(
            at: bundle.fileManager.databaseURL(fileID: "file-1"),
            to: bundle.fileManager.databaseURL(fileID: fileID)
        )
        let metadata = LocalFirstBudgetMetadata(
            localBudgetID: fileID, cloudFileID: fileID, groupID: groupID,
            budgetName: "Budget \(groupID)", encryptionKeyID: nil, nodeID: "node\(fileID.suffix(1))"
        )
        try JSONEncoder.actual.encode(metadata).write(to: bundle.fileManager.metadataURL(fileID: fileID))
        return ActualBudget(budgetID: fileID, cloudFileId: fileID, groupId: groupID, name: "Budget \(groupID)", state: nil)
    }

    func makeRestoredSelectionAppState(
        savedServerURLString: String = "https://sync.example",
        connectionTransportFactory: @escaping @Sendable (URL) -> any ActualServerConnectionTransport
    ) throws -> (
        appState: AppState,
        fileManager: BudgetFileManager,
        keychain: KeychainStore,
        settingsStore: AppSettingsStore
    ) {
        let defaults = try #require(UserDefaults(suiteName: "ActualistTests.\(UUID().uuidString)"))
        let settingsStore = AppSettingsStore(defaults: defaults)
        settingsStore.save(
            AppSettings(
                localFirstServerURLString: savedServerURLString,
                selectedBudgetID: "group-1",
                selectedBudgetName: "Restored Budget",
                selectedLocalFirstFileID: "file-1",
                selectedLocalFirstGroupID: "group-1"
            )
        )
        let keychain = KeychainStore(
            service: "com.sporez.actualist.tests",
            account: UUID().uuidString
        )
        let rootURL = FileManager.default.temporaryDirectory
            .appending(path: "ActualistRestoredSelection-\(UUID().uuidString)", directoryHint: .isDirectory)
        let fileManager = BudgetFileManager(applicationSupportURL: rootURL)
        let store = LocalFirstActualStore(
            keychain: keychain,
            fileManager: fileManager,
            syncTransportFactory: { _ in RecordingSyncTransport() },
            connectionTransportFactory: connectionTransportFactory
        )
        let appState = AppState(
            settingsStore: settingsStore,
            keychain: keychain,
            localFirstStore: store
        )
        return (appState, fileManager, keychain, settingsStore)
    }

    func makeOpenedWritableStoreBundle(
        syncTransportFactory: @escaping @Sendable (URL) -> any ActualSyncTransport = { ActualServerSyncClient(baseURL: $0) },
        encryptionContext: ActualBudgetEncryptionContext? = nil,
        // Synthetic store fixtures do not need the real system Keychain.
        // A fresh fake is created for each omitted argument. Explicit backends
        // are still forwarded. This fake is not a general thread-safe store.
        keychainBackend: any KeychainBackend = FakeKeychainBackend(),
        connectionTransportFactory: @escaping @Sendable (URL) -> any ActualServerConnectionTransport = {
            ActualServerSyncClient(baseURL: $0)
        },
        simpleFINTransportFactory: @escaping @Sendable (URL) -> any SimpleFINServerTransport = {
            ActualServerSimpleFINClient(baseURL: $0)
        },
        enableBankingTransportFactory: (@Sendable (URL) -> any EnableBankingServerTransport)? = nil,
        simpleFINBridgeSession: URLSession? = nil,
        pendingLocalMessageFlushRetryDelays: [Duration] = [.zero, .seconds(2), .seconds(8), .seconds(30)],
        additionalFixtureSQL: String = "",
        reimportFailureCheckpoint: BudgetReimportCheckpoint? = nil,
        budgetFileManager: FileManager = .default,
        transactionFeedPageReadHook: TransactionFeedPageReadHook? = nil,
        backgroundExecution: (any BackgroundExecutionAssertion)? = nil,
        file: String = #fileID
    ) async throws -> OpenedWritableStoreBundle {
        TestDatabaseFixtures.recordStoreBundle()
        let rootURL = FileManager.default.temporaryDirectory
            .appending(path: "ActualistWritableStore-\(UUID().uuidString)", directoryHint: .isDirectory)
        let fileManager = BudgetFileManager(
            applicationSupportURL: rootURL,
            fileManager: budgetFileManager,
            reimportFailureInjector: { checkpoint in
                if checkpoint == reimportFailureCheckpoint {
                    throw LocalFirstTestSyncError.failed
                }
            }
        )
        let fileID = "file-1"
        let metadata = LocalFirstBudgetMetadata(
            localBudgetID: fileID,
            cloudFileID: fileID,
            groupID: "group-1",
            budgetName: "Writable Budget",
            encryptionKeyID: encryptionContext?.keyID,
            nodeID: "node1"
        )
        // The database clone, directories and metadata are file system work:
        // they run off the main actor, behind the shared fixture gate.
        try await TestDatabaseFixtures.installWritableStoreFiles(
            fileManager: fileManager,
            fileID: fileID,
            metadata: metadata,
            additionalSQL: additionalFixtureSQL
        )
        let keychain = KeychainStore(
            service: "com.sporez.actualist.tests",
            account: UUID().uuidString,
            simplefinAccessKeyAccount: UUID().uuidString,
            backend: keychainBackend
        )
        if let encryptionContext {
            try keychain.saveLocalFirstEncryptionKey(
                encryptionContext.keyData, fileID: fileID, keyID: encryptionContext.keyID
            )
        }
        let store = TestDatabaseFixtures.onMain(file: file) {
            LocalFirstActualStore(
                keychain: keychain,
                fileManager: fileManager,
                syncTransportFactory: syncTransportFactory,
                connectionTransportFactory: connectionTransportFactory,
                simpleFINTransportFactory: simpleFINTransportFactory,
                enableBankingTransportFactory: enableBankingTransportFactory,
                simpleFINBridgeSession: simpleFINBridgeSession,
                pendingLocalMessageFlushRetryDelays: pendingLocalMessageFlushRetryDelays,
                backgroundExecution: backgroundExecution
            )
        }
        store.seams.transactionFeedPageReadHook = transactionFeedPageReadHook
        let budget = ActualBudget(
            budgetID: fileID,
            cloudFileId: fileID,
            groupId: "group-1",
            name: "Writable Budget",
            state: nil
        )
        // Each open queues main-actor work, so only a few fixtures open at once.
        // The permit covers the open alone, never the test that uses the store.
        do {
            let permit = await TestFixtureGate.storeOpen.acquire()
            defer { permit.release() }
            _ = try await store.openCachedBudget(budget)
        }
        return OpenedWritableStoreBundle(store: store, fileManager: fileManager, keychain: keychain, budget: budget)
    }

    func makeDate(year: Int, month: Int, day: Int) throws -> Date {
        var components = DateComponents()
        components.calendar = Calendar(identifier: .gregorian)
        components.timeZone = TimeZone(secondsFromGMT: 0)
        components.year = year
        components.month = month
        components.day = day
        components.hour = 12
        return try #require(components.date)
    }

    func remoteMessage(
        index: Int,
        row: String,
        column: String,
        value: LocalFirstSyncValue
    ) -> ActualSyncDecodedMessage {
        ActualSyncDecodedMessage(
            timestamp: String(
                format: "2026-07-25T12:00:00.000Z-%04x-remote",
                index
            ),
            dataset: "transactions",
            row: row,
            column: column,
            serializedValue: value.serialized
        )
    }

    func makeSQLiteFixture(extraSQL: String = "", file: String = #fileID) throws -> URL {
        try TestDatabaseFixtures.makeLedgerFixture(extraSQL: extraSQL, file: file)
    }

    /// The schedule tables and a "Rent" schedule whose rule and next date fall on `dayID` (`yyyy-MM-dd`).
    static func rentScheduleFixtureSQL(dayID: String) -> String {
        """
        ALTER TABLE transactions ADD COLUMN schedule TEXT;
        CREATE TABLE rules (
            id TEXT PRIMARY KEY, stage TEXT, conditions TEXT, actions TEXT,
            conditions_op TEXT DEFAULT 'and', tombstone INTEGER DEFAULT 0
        );
        CREATE TABLE schedules (
            id TEXT PRIMARY KEY, rule TEXT, name TEXT, completed INTEGER DEFAULT 0,
            posts_transaction INTEGER DEFAULT 0, custom_upcoming_length TEXT,
            sort_order REAL, tombstone INTEGER DEFAULT 0
        );
        CREATE TABLE schedules_next_date (
            id TEXT PRIMARY KEY, schedule_id TEXT, local_next_date INTEGER,
            local_next_date_ts INTEGER, base_next_date INTEGER, base_next_date_ts INTEGER,
            tombstone INTEGER DEFAULT 0
        );
        CREATE TABLE preferences (id TEXT PRIMARY KEY, value TEXT);
        INSERT INTO preferences VALUES ('upcomingScheduledTransactionLength', '7');
        INSERT INTO rules VALUES (
            'rent-rule', 'normal',
            '[{"op":"is","field":"account","value":"checking"},{"op":"is","field":"amount","value":-10000},{"op":"is","field":"date","value":"\(dayID)"}]',
            '[{"op":"link-schedule","value":"rent"}]', 'and', 0
        );
        INSERT INTO schedules VALUES ('rent', 'rent-rule', 'Rent', 0, 0, NULL, 1, 0);
        INSERT INTO schedules_next_date VALUES ('rent-next', 'rent', \(PackedDate.packed(fromISO: dayID)), 100, \(PackedDate.packed(fromISO: dayID)), 100, 0);
        """
    }

    func storedCRDTMessages(at databaseURL: URL) throws -> [ActualSyncDecodedMessage] {
        let queue = try DatabaseQueue(path: databaseURL.path)
        return try queue.read { db in
            try Row.fetchAll(
                db,
                sql: """
                    SELECT timestamp, dataset, row, column, value
                    FROM messages_crdt
                    ORDER BY timestamp, dataset, row, column
                    """
            ).map { row in
                ActualSyncDecodedMessage(
                    timestamp: row["timestamp"] ?? "",
                    dataset: row["dataset"] ?? "",
                    row: row["row"] ?? "",
                    column: row["column"] ?? "",
                    serializedValue: row["value"] ?? ""
                )
            }
        }
    }

    func sqliteTables(at databaseURL: URL) throws -> Set<String> {
        let queue = try DatabaseQueue(path: databaseURL.path)
        return try queue.read { db in
            Set(try String.fetchAll(
                db,
                sql: "SELECT name FROM sqlite_master WHERE type = 'table'"
            ))
        }
    }

    func sqliteColumns(_ table: String, at databaseURL: URL) throws -> Set<String> {
        let queue = try DatabaseQueue(path: databaseURL.path)
        return try queue.read { db in
            Set(
                try Row.fetchAll(db, sql: "PRAGMA table_info(\(table))")
                    .compactMap { $0["name"] as String? }
            )
        }
    }
}

extension DatabaseQueue {
    /// GRDB prefers its async `read` from async tests, but `Row` is not Sendable.
    /// Call this from a synchronous function so the sync overload is selected.
    func readSync<T>(_ value: (Database) throws -> T) throws -> T {
        try read(value)
    }
}

extension BudgetTemplateEngine.Category {
    init(
        entries: [BudgetTemplateEntry],
        fromLastMonth: Int,
        copiedBudgetedByLookBack: [Int: Int]
    ) {
        self.init(
            entries: entries,
            fromLastMonth: fromLastMonth,
            copiedBudgetedByLookBack: copiedBudgetedByLookBack,
            isIncome: false
        )
    }
}

extension BudgetDatabase {
    /// Applies remote messages and reports how many changed local data.
    func applyRemoteSyncMessages(_ messages: [ActualSyncDecodedMessage], now: Date = Date()) throws -> Int {
        try applyRemoteSyncMessagesTrackingInserts(messages, now: now).appliedMessageCount
    }
}

extension LocalFirstActualStoreTests {
    /// Lets the next background run ask SimpleFIN again, by forgetting each
    /// account's `last_sync` and this device's last background request.
    func allowAnotherBackgroundSimpleFINDownload(_ bundle: OpenedWritableStoreBundle) throws {
        let url = try bundle.fileManager.databaseURL(fileID: "file-1")
        try DatabaseQueue(path: url.path).write { db in
            try db.execute(sql: "UPDATE accounts SET last_sync = NULL")
            if try db.tableExists("actualist_simplefin_background_attempt") {
                try db.execute(sql: "DELETE FROM actualist_simplefin_background_attempt")
            }
        }
    }
}

extension BankSyncPlanWorkflows {
    /// The plans of a run, throwing a SimpleFIN failure even when Enable
    /// Banking accounts carried on, so planner tests see every failure.
    func downloadBankSyncPlans(
        accountIDs: [String],
        budgetID: String
    ) async throws -> [BankSyncReview.AccountPlan] {
        let run = try await downloadBankSyncRun(accountIDs: accountIDs, budgetID: budgetID)
        if let failure = run.simpleFINFailure { throw failure }
        return run.plans
    }
}

extension LocalFirstActualStore {
    /// Install an already-open fixture actor without running the production open or close path.
    /// A same-budget actor swap keeps omitted metadata and the current generation. Tests that
    /// switch budgets call closeOpenBudget() first so the previous session is retired.
    func installTestSession(
        database: BudgetDatabase,
        budgetID: String,
        generation: Int? = nil,
        fileID: String? = nil,
        groupID: String? = nil,
        nodeID: String? = nil,
        localClockWallTime: String? = nil
    ) {
        precondition(openedBudgetID == nil || openedBudgetID == budgetID)
        if let generation { budgetSessionGeneration = generation }
        session = BudgetSession(
            database: database,
            generation: budgetSessionGeneration,
            budgetID: budgetID,
            cloudFileID: fileID ?? session?.cloudFileID,
            groupID: groupID ?? session?.groupID,
            nodeID: nodeID ?? session?.nodeID,
            localClockWallTime: localClockWallTime ?? session?.localClockWallTime,
            encryptionContext: session?.encryptionContext
        )
    }

    /// One account's download plan through the batched planner.
    func downloadBankSyncPlan(
        accountID: String,
        budgetID: String
    ) async throws -> BankSyncReview.AccountPlan {
        guard let plan = try await bankSyncPlans.downloadBankSyncPlans(
            accountIDs: [accountID],
            budgetID: budgetID
        ).first else {
            throw LocalFirstError.invalidLocalWrite("missing bank sync plan")
        }
        return plan
    }
}
