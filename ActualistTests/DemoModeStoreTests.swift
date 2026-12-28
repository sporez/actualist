import CryptoKit
import Foundation
import GRDB
import Security
import SwiftUI
import Testing
import ZIPFoundation
@testable import Actualist

private let fixtureToday = "2026-08-31"

@MainActor
struct DemoModeStoreTests {
    /// A demo store backed by a throwaway Application Support directory and a
    /// recording sync transport so tests can assert zero server round-trips.
    private func makeDemoStore(transport: ActualSyncTransport) -> (store: LocalFirstActualStore, fileManager: BudgetFileManager) {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "ActualistDemo-\(UUID().uuidString)", directoryHint: .isDirectory)
        let fileManager = BudgetFileManager(applicationSupportURL: root)
        let keychain = KeychainStore(
            service: "com.sporez.actualist.tests",
            account: UUID().uuidString
        )
        let store = LocalFirstActualStore(
            keychain: keychain,
            fileManager: fileManager,
            syncTransportFactory: { _ in transport },
            connectionTransportFactory: { _ in StubConnectionTransport() }
        )
        return (store, fileManager)
    }

    private func makeDate(year: Int, month: Int, day: Int) throws -> Date {
        var components = DateComponents()
        components.calendar = Calendar(identifier: .gregorian)
        components.timeZone = TimeZone(secondsFromGMT: 0)
        components.year = year
        components.month = month
        components.day = day
        components.hour = 12
        return try #require(components.date)
    }

    @Test(arguments: ["actualist-demo-budget-v10", DemoBudget.fileID])
    func restoredDemoKeepsEditsButDropsUploads(fileID: String) async throws {
        let fixtures = LocalFirstActualStoreTests()
        let transport = RecordingSyncTransport()
        let bundle = try await fixtures.makeOpenedWritableStoreBundle(syncTransportFactory: { _ in transport })
        let store = bundle.store
        let budget = try fixtures.installCachedBudget(in: bundle, fileID: fileID, groupID: DemoBudget.groupID)
        try #require(try await store.openCachedBudget(budget))
        let db = try #require(store.database)
        var builder = LocalFirstSyncMessageBuilder()
        let draft = try builder.makeMessage(dataset: "accounts", row: "checking", column: "name", value: .string("Elm"))
        _ = try await db.commitLocalSyncMessagesAndEnqueue([draft])
        store.closeOpenBudget()
        try #require(try await store.openCachedBudget(budget))
        #expect(store.isDemoBudgetActive)
        #expect(try await store.pendingLocalSyncMessageCount(budgetID: budget.syncID) == 0)
        try await store.refresh(budgetID: budget.syncID, serverURLString: "")
        try await store.accounts.refreshAccountsWithBalances(budgetID: budget.syncID)
        #expect(store.accounts.accountDisplays(budgetID: budget.syncID).contains { $0.account.name == "Elm" })
        #expect(await transport.messageCounts().isEmpty)
    }

    @Test func trackingDemoImportsOfflineAndIncomeAssignmentSurvivesReopen() async throws {
        let transport = RecordingSyncTransport()
        let (store, _) = makeDemoStore(transport: transport)
        try await store.demoBudget.openDemoBudget(tracking: true, today: fixtureToday)
        let loaded = try await store.budgetMonth(budgetID: DemoBudget.groupID, selectedMonth: "2026-08")
        #expect(loaded.isTrackingBudget)
        #expect(loaded.month.trackingSummary != nil)
        let assigned = try #require(await store.budget.assignCategoryBudgetAndRefresh(expectedMode: loaded.modeIdentity,
            categoryID: "paycheck", budgeted: 12345, budgetID: DemoBudget.groupID, month: "2026-08") {})
        #expect(assigned.month.categoryGroups.flatMap(\.categories).first { $0.id == "paycheck" }?.budgeted == 12345)
        store.closeOpenBudget()
        try await store.demoBudget.openDemoBudget(today: "2027-01-01")
        let reopened = try await store.budgetMonth(budgetID: DemoBudget.groupID, selectedMonth: "2026-08")
        #expect(reopened.isTrackingBudget)
        #expect(reopened.month.categoryGroups.flatMap(\.categories).first { $0.id == "paycheck" }?.budgeted == 12345)
        #expect(await transport.messageCounts().isEmpty)
    }

    @Test func openDemoBudgetInstallsAndOpensDemoBudget() async throws {
        let transport = RecordingSyncTransport()
        let (store, fileManager) = makeDemoStore(transport: transport)

        try await store.demoBudget.openDemoBudget(today: fixtureToday)

        #expect(store.isDemoBudgetActive)
        #expect(store.isOpen(budgetID: DemoBudget.groupID))
        #expect(store.openedBudgetID == DemoBudget.groupID)
        #expect(fileManager.importedDatabaseExists(fileID: DemoBudget.fileID))

        // Account displays are warmed after the first Budget frame, not by the open.
        try await store.accounts.refreshAccountsWithBalances(budgetID: DemoBudget.groupID)
        let accounts = store.accounts.accountDisplays(budgetID: DemoBudget.groupID)
        #expect(accounts.count == 6)
        #expect(Set(accounts.compactMap { $0.account.accountGroupId }) == ["daily", "reserves"])
        let loan = try #require(accounts.first { $0.id == "carloan" })
        #expect(loan.account.closed && loan.balance == 0)
        #expect(accounts.first { $0.id == "cash" }?.balance == 5050)
        #expect(accounts.first { $0.id == "invest" }?.balance == 9062299)
        #expect(accounts.first { $0.id == "checking" }?.hasUserNote == true)
        let budgetMonth = try await store.budgetMonth(
            budgetID: DemoBudget.groupID,
            selectedMonth: DemoBudget.fixtureMonth
        ).month
        #expect(budgetMonth.month == DemoBudget.fixtureMonth)
        #expect(budgetMonth.hasUserNote)
        #expect(budgetMonth.categoryGroups.first { $0.id == "essentials" }?.hasUserNote == true)
        #expect(
            budgetMonth.categoryGroups
                .flatMap(\.categories)
                .first { $0.id == "groceries" }?.hasUserNote == true
        )
        let categories = budgetMonth.categoryGroups.flatMap(\.categories)
        let vacation = try #require(categories.first { $0.id == "vacation" })
        #expect(vacation.carryover && vacation.balance == 90000)
        #expect(vacation.goal == BudgetCategoryGoal(amount: 150000, isLongGoal: true))
        let groceries = try #require(categories.first { $0.id == "groceries" })
        #expect(groceries.goal == BudgetCategoryGoal(amount: 35000, isLongGoal: false))
        #expect(groceries.budgeted == 30000)
        #expect((0..<100000).contains(budgetMonth.toBudget))
        #expect(categories.filter { $0.balance < 0 }.map(\.id) == ["transportation"])
        let schedules = try await store.schedules.refreshSchedules(budgetID: DemoBudget.groupID, asOf: fixtureToday)
        #expect(schedules.schedules.allSatisfy { $0.unsupportedReasons.isEmpty })
        #expect(Set(schedules.schedules.map(\.status)) == Set(ScheduleStatus.allCases))
        try await store.rules.refreshRules(budgetID: DemoBudget.groupID)
        let rules = try #require(store.rules.cachedRules(budgetID: DemoBudget.groupID))
        let examples = rules.filter { ["identify-farm", "club-fees", "tag-outings", "market-basket"].contains($0.id) }
        #expect(examples.count == 4)
        #expect(Set(examples.compactMap { $0.draft?.stage }) == Set(RuleStage.allCases))
        #expect(examples.first { $0.id == "market-basket" }?.draft?.actions.filter { $0.operation == "set-split-amount" }.count == 2)
        let saved = try await store.savedFilters.refreshSavedTransactionFilters(budgetID: DemoBudget.groupID)
        guard case .available(let filters) = saved else {
            Issue.record("Demo filters unavailable")
            return
        }
        #expect(filters.map(\.id) == ["food", "large"])
        #expect(filters.allSatisfy { $0.isSupported })
        try await checkDemoLedger(store.requireDatabase(for: DemoBudget.groupID))
        // The bundled artifact's digest matches the committed constants.
        let archive = try DemoBudget.bundledArchiveData()
        let archiveDigest = SHA256.hash(data: archive).map { String(format: "%02x", $0) }.joined()
        #expect(archiveDigest == DemoBudget.artifactSHA256 && archive.count == DemoBudget.artifactByteCount)
        // Opening the demo budget never touches a sync transport.
        #expect(await transport.messageCounts().isEmpty)
    }

    @Test(arguments: ["2025-02-01", "2026-08-15", "2026-12-31", "2027-01-01", "2028-02-29"])
    func demoInstallationKeepsMonthlyActivityAndScheduleStatuses(today: String) async throws {
        let (store, _) = makeDemoStore(transport: RecordingSyncTransport())
        let tracking = today == "2028-02-29"
        try await store.demoBudget.openDemoBudget(tracking: tracking, today: today)
        let id = DemoBudget.groupID
        let month = try #require(YearMonth.canonicalID(today))
        let budget = try await store.budgetMonth(budgetID: id, selectedMonth: month)
        #expect(budget.isTrackingBudget == tracking)
        #expect(budget.month.hasUserNote)
        #expect(budget.month.categoryGroups.flatMap(\.categories).first { $0.id == "groceries" }?.budgeted == (tracking ? 100 : 30000))
        if !tracking { #expect(budget.month.forNextMonth == 45000) }
        let loaded = try await store.schedules.refreshSchedules(budgetID: id, asOf: today)
        #expect(loaded.schedules.allSatisfy { $0.unsupportedReasons.isEmpty })
        let expected: [String: ScheduleStatus] = [
            "annual-insurance": .scheduled, "power": .paid, "camp-deposit": .completed,
            "lessons": .missed, "produce": .due, "bonus": .upcoming
        ]
        #expect(Dictionary(uniqueKeysWithValues: loaded.schedules.map { ($0.id, $0.status) }) == expected)
        try await checkDemoLedger(store.requireDatabase(for: id), today: today)
    }

    @Test func failedShiftDoesNotPublishAnInstalledDemo() async throws {
        let (store, files) = makeDemoStore(transport: RecordingSyncTransport())
        // The later schedule would cross into a five-digit year, after the
        // ledger has already moved inside the install transaction.
        await #expect(throws: LocalFirstError.invalidDownloadedBudget) {
            try await store.demoBudget.openDemoBudget(today: "9999-12-31")
        }
        #expect(!files.importedDatabaseExists(fileID: DemoBudget.fileID))
        #expect(try files.loadMetadata(fileID: DemoBudget.fileID) == nil)
        #expect(!store.isDemoBudgetActive)
    }

    @Test func reentryWithStaleVersionReinstalls() async throws {
        let transport = RecordingSyncTransport()
        let (store, fileManager) = makeDemoStore(transport: transport)

        try await store.demoBudget.openDemoBudget(today: fixtureToday)
        // Simulate a stale fixture from an older app build by downgrading the
        // persisted cloudFileID on disk.
        let stale = LocalFirstBudgetMetadata(
            localBudgetID: DemoBudget.fileID,
            cloudFileID: "actualist-demo-budget-v0",
            groupID: DemoBudget.groupID,
            budgetName: DemoBudget.name,
            encryptionKeyID: nil,
            nodeID: DemoBudget.nodeID
        )
        try JSONEncoder.actual.encode(stale).write(to: fileManager.metadataURL(fileID: DemoBudget.fileID))
        store.closeOpenBudget()

        try await store.demoBudget.openDemoBudget(today: fixtureToday)

        #expect(store.isDemoBudgetActive)
        #expect(store.isOpen(budgetID: DemoBudget.groupID))
        let restored = try fileManager.loadMetadata(fileID: DemoBudget.fileID)
        #expect(restored?.cloudFileID == DemoBudget.fileID)
        #expect(await transport.messageCounts().isEmpty)
    }

    @Test func writesApplyLocallyAndOutboxIsDrained() async throws {
        let transport = RecordingSyncTransport()
        let (store, _) = makeDemoStore(transport: transport)

        try await store.demoBudget.openDemoBudget(today: fixtureToday)
        let budgetID = DemoBudget.groupID

        let draft = TransactionDraft(
            accountID: "checking",
            date: try makeDate(year: 2026, month: 8, day: 5),
            amountMinorUnits: -4321,
            payeeID: "grocer",
            payeeName: "Fresh Market",
            categoryID: "groceries",
            notes: "Demo write",
            cleared: false,
            isTransfer: false
        )
        _ = try await store.transactions.createTransactionAndRefresh(
            draft,
            budgetID: budgetID,
            didCreate: {}
        )

        // Demo mode drains the outbox immediately; no pending local messages.
        let pending = try await store.pendingLocalSyncMessageCount(budgetID: budgetID)
        #expect(pending == 0)
        #expect(store.syncStatus?.pendingLocalMessageCount == 0)
        // The local write still never reached a server.
        #expect(await transport.messageCounts().isEmpty)

        let rows = try await store.history.recentBudgetActions(budgetID: budgetID)
        let row = try #require(rows.first)
        #expect(row.kind == .createTransaction)
        try await store.history.undoBudgetActionAndRefresh(actionID: row.id, budgetID: budgetID)
        #expect(try await store.history.recentBudgetActions(budgetID: budgetID).first?.status == .undone)
        #expect(try await store.pendingLocalSyncMessageCount(budgetID: budgetID) == 0)
        #expect(await transport.messageCounts().isEmpty)
    }

    @Test func refreshPerformsZeroTransportCalls() async throws {
        let transport = RecordingSyncTransport()
        let (store, _) = makeDemoStore(transport: transport)

        try await store.demoBudget.openDemoBudget(today: fixtureToday)
        let budgetID = DemoBudget.groupID

        try await store.refresh(budgetID: budgetID, serverURLString: "")
        #expect(await transport.messageCounts().isEmpty)

        // pullAndReload directly is also transport-free in demo.
        _ = try await store.pullAndReload(budgetID: budgetID, serverURLString: "")
        #expect(await transport.messageCounts().isEmpty)
    }

    @Test func demoHoldAndReleasePersistWithoutServerContact() async throws {
        let transport = RecordingSyncTransport()
        let (store, _) = makeDemoStore(transport: transport)
        try await store.demoBudget.openDemoBudget(today: fixtureToday)
        let review = try await store.holds.budgetHoldReview(budgetID: DemoBudget.groupID, month: DemoBudget.fixtureMonth)
        #expect(review.heldAmount == 45000)
        let held = try #require(await store.holds.applyBudgetHoldAndRefresh(
            command: .hold(amount: 100), review: review, budgetID: DemoBudget.groupID
        ))
        #expect(held.month.forNextMonth == 45100)
        #expect(held.month.toBudget == review.toBudget - 100)
        store.closeOpenBudget()
        try await store.demoBudget.openDemoBudget(today: "2027-01-01")
        let reopened = try await store.holds.budgetHoldReview(budgetID: DemoBudget.groupID, month: DemoBudget.fixtureMonth)
        #expect(reopened.heldAmount == 45100)
        let released = try #require(await store.holds.applyBudgetHoldAndRefresh(
            command: .reset, review: reopened, budgetID: DemoBudget.groupID
        ))
        #expect(released.month.toBudget == review.toBudget + 45000)
        #expect(released.month.forNextMonth == 0)
        #expect(try await store.pendingLocalSyncMessageCount(budgetID: DemoBudget.groupID) == 0)
        #expect(await transport.messageCounts().isEmpty)
    }

    @Test func importedBudgetGoneAfterExit() async throws {
        let transport = RecordingSyncTransport()
        let (store, fileManager) = makeDemoStore(transport: transport)

        try await store.demoBudget.openDemoBudget(today: fixtureToday)
        #expect(fileManager.importedDatabaseExists(fileID: DemoBudget.fileID))

        store.closeOpenBudget()
        try await store.eraseLocalData()

        #expect(!fileManager.importedDatabaseExists(fileID: DemoBudget.fileID))
        #expect(!store.isDemoBudgetActive)
    }

    @Test func demoBudgetHasEditableAndReadOnlyTemplates() async throws {
        let transport = RecordingSyncTransport()
        let (store, _) = makeDemoStore(transport: transport)
        try await store.demoBudget.openDemoBudget(today: fixtureToday)
        let budgetID = DemoBudget.groupID

        let rent = try await store.templates.categoryTemplateEditorSnapshot(
            categoryID: "rent",
            budgetID: budgetID
        )
        #expect(rent.lock == .editable)
        #expect(rent.hasDefinition)
        #expect(rent.drafts.map(\.kind) == [.monthlyFixed, .remainder])

        let groceries = try await store.templates.categoryTemplateEditorSnapshot(
            categoryID: "groceries",
            budgetID: budgetID
        )
        #expect(groceries.lock == .readOnly(.noteManaged))
        #expect(groceries.hasDefinition)

        let browser = try await store.templates.categoryTemplateBrowserSnapshot(budgetID: budgetID)
        #expect(browser.categories.contains { $0.id == "rent" && $0.hasDefinition && $0.lock == .editable })
        #expect(browser.categories.contains { $0.id == "groceries" && $0.hasDefinition && $0.lock == .readOnly(.noteManaged) })
        #expect(await transport.messageCounts().isEmpty)
    }

    @Test func demoBudgetCoversEveryTemplateFamilyAndEmptyAddDoor() async throws {
        let transport = RecordingSyncTransport()
        let (store, _) = makeDemoStore(transport: transport)
        try await store.demoBudget.openDemoBudget(today: fixtureToday)
        let budgetID = DemoBudget.groupID

        let expectedKinds: [String: [BudgetTemplateKind]] = [
            "rent": [.monthlyFixed, .remainder],
            "utilities": [.monthlyFixed],
            "transportation": [.monthlyFixed, .balanceLimit],
            "insurance": [.monthlyFixed, .balanceLimit, .refill],
            "dining": [.dateTarget],
            "entertainment": [.dateTarget],
            "subscriptions": [.percentage],
            "shopping": [.copy],
            "personal_care": [.average],
            "emergency_fund": [.schedule],
            "vacation": [.goal],
        ]
        for (categoryID, kinds) in expectedKinds {
            let snapshot = try await store.templates.categoryTemplateEditorSnapshot(
                categoryID: categoryID,
                budgetID: budgetID
            )
            #expect(snapshot.lock == .editable)
            #expect(snapshot.drafts.map(\.kind) == kinds)
            #expect(snapshot.drafts.contains { $0.description != nil })

            let preview = try await store.templates.previewBudgetTemplate(
                command: .category(categoryID),
                budgetID: budgetID,
                month: DemoBudget.fixtureMonth
            )
            #expect(preview.categories.allSatisfy { $0.categoryID == categoryID })
        }

        let rent = try await store.templates.categoryTemplateEditorSnapshot(
            categoryID: "rent",
            budgetID: budgetID
        )
        #expect(rent.drafts.first?.description == "Set aside before weekend plans.\nReview after payday.")

        let schedule = try await store.templates.categoryTemplateEditorSnapshot(
            categoryID: "emergency_fund",
            budgetID: budgetID
        )
        #expect(schedule.schedules == [
            BudgetTemplateScheduleOption(id: "annual-insurance", name: "Annual Insurance"),
            BudgetTemplateScheduleOption(id: "power", name: "Electric Bill"),
            BudgetTemplateScheduleOption(id: "produce", name: "Produce Box"),
            BudgetTemplateScheduleOption(id: "lessons", name: "Swim Lessons"),
            BudgetTemplateScheduleOption(id: "bonus", name: "Year End Bonus")
        ])
        #expect(schedule.drafts.first == .schedule(
            name: "Annual Insurance",
            scheduleId: "annual-insurance",
            priority: 1,
            full: true,
            adjustment: .fixed(50),
            description: "Cover the full annual bill when due."
        ))

        let groceries = try await store.templates.categoryTemplateEditorSnapshot(
            categoryID: "groceries",
            budgetID: budgetID
        )
        #expect(groceries.lock == .readOnly(.noteManaged))

        let empty = try await store.templates.categoryTemplateEditorSnapshot(
            categoryID: "retirement",
            budgetID: budgetID
        )
        #expect(empty.lock == .editable)
        #expect(empty.hasDefinition == false)
        #expect(empty.drafts.isEmpty)

        let browser = try await store.templates.categoryTemplateBrowserSnapshot(budgetID: budgetID)
        #expect(browser.categories.filter(\.hasDefinition).count == expectedKinds.count + 1)
        #expect(browser.categories.first { $0.id == "retirement" }?.hasDefinition == false)
        #expect(await transport.messageCounts().isEmpty)
    }
}

private func checkDemoLedger(_ database: isolated BudgetDatabase, today: String = fixtureToday) throws {
    try database.queue.read { db in
        let last = PackedDate.packed(fromISO: today)
        #expect(try Int.fetchOne(db, sql: "SELECT MAX(date) FROM transactions") == last)
        #expect(try Int.fetchOne(db, sql: "SELECT date FROM transactions WHERE schedule = 'power'") == last)
        let months = try Int.fetchAll(db, sql: "SELECT DISTINCT date / 100 FROM transactions ORDER BY 1")
        #expect(months == (-12...0).map { YearMonth.shiftedUnchecked(packed: last / 100, by: $0) })
        let month = YearMonth.id(packed: last / 100)
        let targets = try Row.fetchOne(db, sql: """
            SELECT json_extract(goal_def, '$[0].from') AS start, json_extract(goal_def, '$[0].month') AS target
            FROM categories WHERE id = 'entertainment'
            """)
        #expect((targets?["start"] as String?) == YearMonth.shiftedID(month, by: 1))
        #expect((targets?["target"] as String?) == YearMonth.shiftedID(month, by: 3))
        let totals = try Int.fetchAll(db, sql: """
            SELECT SUM(amount) FROM transactions WHERE NOT isParent GROUP BY date / 100 ORDER BY date / 100
            """)
        #expect(totals == [
            3600000, 721003, 425016, 906679, 682813, 361193, 795390,
            544889, 1027568, -216364, 989315, 285782, 722315
        ])
        for row in try Row.fetchAll(db, sql: """
            SELECT n.*, coalesce(json_extract(j.value, '$.value.start'), json_extract(j.value, '$.value')) AS ruleDay
            FROM schedules_next_date n JOIN schedules s ON s.id = n.schedule_id JOIN rules r ON r.id = s.rule,
                 json_each(r.conditions) j WHERE json_extract(j.value, '$.field') = 'date'
            """) {
            let day: String = row["ruleDay"]
            let millis = try #require(ActualDateOnly.epochDay(day)) * 86_400_000
            for key in ["local_next_date", "base_next_date"] {
                #expect((row[key] as Int) == PackedDate.packed(fromISO: day))
                #expect((row[key + "_ts"] as Int) == millis)
            }
        }
        let parents = try String.fetchAll(db, sql: """
            SELECT p.id FROM transactions p JOIN transactions c ON c.parent_id = p.id
            WHERE p.isParent = 1 AND c.isChild = 1 AND p.acct = c.acct AND p.date = c.date
            GROUP BY p.id HAVING COUNT(*) = 2 AND SUM(c.amount) = p.amount ORDER BY p.id
            """)
        #expect(parents == ["camp", "market"])
        let transfers = try Int.fetchOne(db, sql: """
            SELECT COUNT(*) FROM transactions t
            JOIN transactions u ON t.transferred_id = u.id AND u.transferred_id = t.id
            JOIN payees p ON p.id = t.description AND p.transfer_acct = u.acct
            WHERE t.amount = -u.amount AND t.date = u.date
            """)
        #expect(transfers == 98)
        #expect(try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM transactions WHERE transferred_id IS NOT NULL") == transfers)
        #expect(try Int.fetchOne(db, sql: "SELECT COUNT(DISTINCT date / 100) FROM transactions WHERE NOT starting_balance_flag") == 12)
        #expect(try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM transactions WHERE reconciled AND NOT cleared") == 0)
        #expect(try Int.fetchOne(db, sql: "SELECT reconciled FROM transactions WHERE id = 'supper'") == 1)
    }
}
