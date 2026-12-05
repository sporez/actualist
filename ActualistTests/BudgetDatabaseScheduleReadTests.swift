import Foundation
import Testing
@testable import Actualist

@MainActor
@Suite("Budget database schedule reads")
struct BudgetDatabaseScheduleReadTests {
    private let support = LocalFirstActualStoreTests()

    @Test func localNextDateWinsOnlyAtEqualTimestampAndBaseWinsAfterReset() async throws {
        let loaded = try await makeLoadedSchedules()
        #expect(loaded.detail(id: "due")?.effectiveNextDate == "2026-09-27")
        #expect(loaded.detail(id: "base-reset")?.effectiveNextDate == "2026-10-05")
        #expect(loaded.detail(id: "due")?.occurrenceIdentity.localNextDateTimestamp == "100")
    }

    @Test func statusPrecedenceAndOccurrenceMatchingMirrorPinnedReadRules() async throws {
        let loaded = try await makeLoadedSchedules()
        #expect(loaded.detail(id: "due")?.status == .due)
        #expect(loaded.detail(id: "missed")?.status == .missed)
        #expect(loaded.detail(id: "upcoming")?.status == .upcoming)
        #expect(loaded.detail(id: "scheduled")?.status == .scheduled)
        #expect(loaded.detail(id: "custom-short")?.status == .scheduled)
        #expect(loaded.detail(id: "manual-paid")?.status == .paid)
        #expect(loaded.detail(id: "auto-exact")?.status == .upcoming)
        #expect(loaded.detail(id: "completed")?.status == .completed)
    }

    @Test func exactApproximateAndRangeAmountsUseActualPostingValues() async throws {
        let loaded = try await makeLoadedSchedules()
        #expect(loaded.detail(id: "due")?.amount == .exact(-10_000))
        #expect(loaded.detail(id: "upcoming")?.amount == .approximate(-2_500))
        #expect(
            loaded.detail(id: "scheduled")?.amount
                == .range(lower: -5_001, upper: -3_000, postingAmount: -4_000)
        )
    }

    @Test func closedAndMissingReferencesRemainVisible() async throws {
        let loaded = try await makeLoadedSchedules()
        #expect(loaded.detail(id: "scheduled")?.account.availability == .closed)
        #expect(loaded.detail(id: "scheduled")?.account.name == "Closed")
        #expect(loaded.detail(id: "missing-refs")?.account.availability == .missing)
        #expect(loaded.detail(id: "missing-refs")?.payee.isMissing == true)
        #expect(loaded.schedules.contains { $0.id == "missing-refs" })
    }

    @Test func mappedPayeeAndRawUnsupportedJSONArePreserved() async throws {
        let loaded = try await makeLoadedSchedules()
        #expect(loaded.detail(id: "due")?.payee.id == "landlord")
        #expect(loaded.detail(id: "due")?.payee.name == "Landlord")
        let unsupported = try #require(loaded.detail(id: "unsupported"))
        #expect(unsupported.rawConditionsJSON?.contains("fortnightly") == true)
        #expect(unsupported.rawActionsJSON?.contains("custom-action") == true)
        #expect(unsupported.unsupportedReasons.contains(.unsupportedDate))
        #expect(unsupported.unsupportedReasons.contains(.unsupportedActions))
        #expect(unsupported.capabilities.canEditMetadata)
        #expect(unsupported.capabilities.canEditAmount)
        #expect(!unsupported.capabilities.canEditDate)
    }

    @Test func preferredAliasesAndMalformedDateMatchingFollowPinnedReadSemantics() async throws {
        let loaded = try await makeLoadedSchedules()
        let aliases = try #require(loaded.detail(id: "preferred-aliases"))
        #expect(aliases.account.id == "checking")
        #expect(aliases.payee.id == "landlord")
        #expect(loaded.detail(id: "malformed-exact")?.status == .upcoming)
        #expect(loaded.detail(id: "malformed-approximate")?.status == .paid)
    }

    @Test func malformedWeekendAndRuleLinkageStayReadableButBlockMutations() async throws {
        let loaded = try await makeLoadedSchedules()
        let weekend = try #require(loaded.detail(id: "missing-weekend-mode"))
        #expect(weekend.unsupportedReasons.contains(.unsupportedDate))
        #expect(weekend.capabilities.canEditMetadata)
        #expect(!weekend.capabilities.canEditDate)
        #expect(!weekend.capabilities.canPost)

        for id in ["empty-link", "mismatched-link", "missing-link", "duplicate-link"] {
            let detail = try #require(loaded.detail(id: id))
            #expect(detail.unsupportedReasons.contains(.corruptRuleLinkage))
            #expect(detail.capabilities.canRead)
            #expect(!detail.capabilities.canEditMetadata)
            #expect(!detail.capabilities.canEditAccount)
            #expect(!detail.capabilities.canEditPayee)
            #expect(!detail.capabilities.canEditAmount)
            #expect(!detail.capabilities.canEditDate)
            #expect(!detail.capabilities.canPost)
        }
    }

    @Test func splitParentAndPairedTransferRowsMarkOccurrencesPaid() async throws {
        let loaded = try await makeLoadedSchedules()
        #expect(loaded.detail(id: "split-parent-paid")?.status == .paid)
        #expect(loaded.detail(id: "transfer-paid")?.status == .paid)
    }

    @Test func nextDateTombstonesAreIgnoredAndLiveDuplicatesAreAmbiguous() async throws {
        let loaded = try await makeLoadedSchedules()
        #expect(loaded.detail(id: "due")?.effectiveNextDate == "2026-09-27")
        let duplicate = try #require(loaded.detail(id: "duplicate-next"))
        #expect(duplicate.effectiveNextDate == nil)
        #expect(duplicate.unsupportedReasons.contains(.ambiguousNextDate))
        // This fixture also shares exact-rule with other live schedules.
        #expect(!duplicate.capabilities.canEditMetadata)
        #expect(!duplicate.capabilities.canEditPayee)
        #expect(!duplicate.capabilities.canEditAmount)
        #expect(!duplicate.capabilities.canEditAccount)
        #expect(!duplicate.capabilities.canEditDate)
        #expect(!duplicate.capabilities.canPost)
    }

    @Test func capabilitiesRemainOperationSpecificForUnsupportedDefinitions() async throws {
        let loaded = try await makeLoadedSchedules()
        let detail = try #require(loaded.detail(id: "skip-safe"))
        #expect(detail.unsupportedReasons.contains(.missingAmount))
        #expect(detail.unsupportedReasons.contains(.unsupportedActions))
        #expect(detail.capabilities.canSkip)
        #expect(detail.capabilities.canDelete)
        #expect(detail.capabilities.canEditMetadata)
        #expect(detail.capabilities.canEditAccount)
        #expect(!detail.capabilities.canEditAmount)
        #expect(detail.capabilities.canEditDate)
        #expect(!detail.capabilities.canPost)
        let ambiguous = try #require(loaded.detail(id: "ambiguous-date"))
        #expect(ambiguous.unsupportedReasons.contains(.unsupportedDate))
        #expect(!ambiguous.capabilities.canSkip)
    }

    @Test func tombstonesAreOmittedAndDeterministicSortUsesCompletionDateAndID() async throws {
        let loaded = try await makeLoadedSchedules()
        #expect(!loaded.schedules.contains { $0.id == "deleted" })
        #expect(loaded.schedules.last?.id == "completed")
        let active = loaded.schedules.filter { $0.status != .completed }
        #expect(active == active.sorted { ($0.effectiveNextDate ?? "9999") < ($1.effectiveNextDate ?? "9999") || ($0.effectiveNextDate == $1.effectiveNextDate && $0.id < $1.id) })
    }

    @Test func missingOptionalColumnsAndCorruptLinkageStayReadable() async throws {
        let url = try support.makeSQLiteFixture(extraSQL: """
            CREATE TABLE schedules (id TEXT PRIMARY KEY, rule TEXT);
            INSERT INTO schedules VALUES ('legacy', 'missing-rule');
            """)
        let database = try await TestDatabaseFixtures.openedDatabase(at: url)
        let loaded = try await ScheduleSQL.fetchSchedules(
            budgetID: "legacy-budget",
            today: "2026-09-27",
            in: database
        )
        let detail = try #require(loaded.detail(id: "legacy"))
        #expect(detail.status == .scheduled)
        #expect(detail.unsupportedReasons.contains(.missingRule))
        #expect(detail.unsupportedReasons.contains(.missingNextDate))
        #expect(!detail.capabilities.canDelete)
        #expect(detail.name == nil)
        #expect(!loaded.supportsAuthoring)
    }

    @Test func missingNextDateSchemaOnlyDisablesOccurrenceDependentCapabilities() async throws {
        let url = try support.makeSQLiteFixture(extraSQL: """
            CREATE TABLE rules (
                id TEXT PRIMARY KEY, conditions TEXT, actions TEXT, tombstone INTEGER DEFAULT 0
            );
            CREATE TABLE schedules (
                id TEXT PRIMARY KEY, rule TEXT, name TEXT, completed INTEGER DEFAULT 0,
                posts_transaction INTEGER DEFAULT 0, custom_upcoming_length TEXT,
                tombstone INTEGER DEFAULT 0
            );
            INSERT INTO rules VALUES (
                'rule',
                '[{"op":"is","field":"account","value":"checking"},{"op":"is","field":"amount","value":-100},{"op":"is","field":"date","value":"2026-10-01"}]',
                '[{"op":"link-schedule","value":"legacy"}]', 0
            );
            INSERT INTO schedules VALUES ('legacy', 'rule', 'Legacy', 0, 0, NULL, 0);
            """)
        let database = try await TestDatabaseFixtures.openedDatabase(at: url)
        let loaded = try await ScheduleSQL.fetchSchedules(budgetID: "budget", today: "2026-09-27", in: database)
        let detail = try #require(loaded.detail(id: "legacy"))
        #expect(detail.capabilities.canEditMetadata)
        #expect(detail.capabilities.canEditPayee)
        #expect(detail.capabilities.canEditAmount)
        #expect(!detail.capabilities.canEditAccount)
        #expect(!detail.capabilities.canEditDate)
        #expect(!detail.capabilities.canSkip)
        #expect(detail.capabilities.canComplete)
        #expect(detail.capabilities.canDelete)
        // Authoring needs the full next-date schema, so this budget cannot
        // accept new schedules even though metadata edits remain available.
        #expect(!loaded.supportsAuthoring)
    }

    @Test func authoringCapabilityMirrorsTheColumnsScheduleCreationRequires() async throws {
        // The full fixture carries every column scheduleCreationMessages needs.
        let complete = try await makeLoadedSchedules()
        #expect(complete.supportsAuthoring)

        // Missing posts_transaction is the old-server demo budget's schema.
        let legacy = try support.makeSQLiteFixture(extraSQL: """
            CREATE TABLE rules (
                id TEXT PRIMARY KEY, conditions TEXT, actions TEXT,
                tombstone INTEGER DEFAULT 0
            );
            CREATE TABLE schedules (
                id TEXT PRIMARY KEY, rule TEXT, name TEXT,
                completed INTEGER DEFAULT 0, tombstone INTEGER DEFAULT 0
            );
            CREATE TABLE schedules_next_date (
                id TEXT PRIMARY KEY, schedule_id TEXT, local_next_date INTEGER,
                local_next_date_ts INTEGER, base_next_date INTEGER,
                base_next_date_ts INTEGER, tombstone INTEGER DEFAULT 0
            );
            """)
        let legacyDatabase = try await TestDatabaseFixtures.openedDatabase(at: legacy)
        let legacyLoaded = try await ScheduleSQL.fetchSchedules(
            budgetID: "legacy-budget",
            today: "2026-09-27",
            in: legacyDatabase
        )
        #expect(!legacyLoaded.supportsAuthoring)

        // A budget without a schedules table at all cannot accept authoring.
        let missingTable = try support.makeSQLiteFixture(extraSQL: "")
        let missingTableDatabase = try await TestDatabaseFixtures.openedDatabase(at: missingTable)
        let missingTableLoaded = try await ScheduleSQL.fetchSchedules(
            budgetID: "budget",
            today: "2026-09-27",
            in: missingTableDatabase
        )
        #expect(!missingTableLoaded.supportsAuthoring)
    }

    private func makeLoadedSchedules() async throws -> LoadedSchedules {
        let url = try support.makeSQLiteFixture(extraSQL: fixtureSQL)
        let database = try await TestDatabaseFixtures.openedDatabase(at: url)
        return try await ScheduleSQL.fetchSchedules(
            budgetID: "budget",
            today: "2026-09-27",
            in: database
        )
    }

    private var fixtureSQL: String {
        """
        ALTER TABLE transactions ADD COLUMN schedule TEXT;
        ALTER TABLE transactions ADD COLUMN transferred_id TEXT;
        CREATE TABLE payee_mapping (
            id TEXT PRIMARY KEY,
            transferId TEXT,
            targetId TEXT
        );
        CREATE TABLE payees (
            id TEXT PRIMARY KEY,
            name TEXT,
            tombstone INTEGER DEFAULT 0
        );
        CREATE TABLE rules (
            id TEXT PRIMARY KEY,
            conditions TEXT,
            actions TEXT,
            tombstone INTEGER DEFAULT 0
        );
        CREATE TABLE schedules (
            id TEXT PRIMARY KEY,
            rule TEXT,
            name TEXT,
            completed INTEGER DEFAULT 0,
            posts_transaction INTEGER DEFAULT 0,
            custom_upcoming_length TEXT,
            sort_order REAL,
            tombstone INTEGER DEFAULT 0
        );
        CREATE TABLE schedules_next_date (
            id TEXT PRIMARY KEY,
            schedule_id TEXT,
            local_next_date INTEGER,
            local_next_date_ts INTEGER,
            base_next_date INTEGER,
            base_next_date_ts INTEGER,
            tombstone INTEGER DEFAULT 0
        );
        CREATE TABLE preferences (id TEXT PRIMARY KEY, value TEXT);
        INSERT INTO preferences VALUES ('upcomingScheduledTransactionLength', '7');
        INSERT INTO accounts VALUES ('closed', 'Closed', 0, 1, 0, 2);
        INSERT INTO payees VALUES ('landlord', 'Landlord', 0);
        INSERT INTO payees VALUES ('gone-payee', 'Coincident ID', 0);
        INSERT INTO payee_mapping (id, transferId, targetId) VALUES ('landlord-map', NULL, 'landlord');
        INSERT INTO payee_mapping (id, transferId, targetId) VALUES ('gone-map', NULL, 'gone-payee');

        INSERT INTO rules VALUES ('exact-rule',
          '[{"op":"is","field":"account","value":"checking"},{"op":"is","field":"description","value":"landlord-map"},{"op":"is","field":"amount","value":-10000},{"op":"is","field":"date","value":"2026-09-27"}]',
          '[{"op":"link-schedule","value":"due"}]', 0);
        INSERT INTO rules VALUES ('approx-rule',
          '[{"op":"is","field":"account","value":"checking"},{"op":"isapprox","field":"amount","value":-2500},{"op":"isapprox","field":"date","value":{"start":"2026-09-29","frequency":"monthly"}}]',
          '[{"op":"link-schedule","value":"upcoming"}]', 0);
        INSERT INTO rules VALUES ('range-rule',
          '[{"op":"is","field":"account","value":"closed"},{"op":"isbetween","field":"amount","value":{"num1":-5001,"num2":-3000}},{"op":"isapprox","field":"date","value":{"start":"2026-10-15","frequency":"monthly"}}]',
          '[{"op":"link-schedule","value":"scheduled"}]', 0);
        INSERT INTO rules VALUES ('missing-rule-ref',
          '[{"op":"is","field":"account","value":"gone"},{"op":"is","field":"description","value":"gone-payee"},{"op":"is","field":"amount","value":-100},{"op":"is","field":"date","value":"2026-09-28"}]',
          '[{"op":"link-schedule","value":"missing-refs"}]', 0);
        INSERT INTO rules VALUES ('unsupported-rule',
          '[{"op":"is","field":"amount","value":-100},{"op":"isapprox","field":"date","value":{"start":"2026-09-28","frequency":"fortnightly"}}]',
          '[{"op":"link-schedule","value":"unsupported"},{"op":"custom-action","value":{"keep":true}}]', 0);
        INSERT INTO rules VALUES ('skip-safe-rule',
          '[{"op":"is","field":"account","value":"checking"},{"op":"isapprox","field":"date","value":{"start":"2026-10-01","frequency":"monthly"}}]',
          '[{"op":"link-schedule","value":"skip-safe"},{"op":"custom-action","value":{"keep":true}}]', 0);
        INSERT INTO rules VALUES ('ambiguous-date-rule',
          '[{"op":"is","field":"account","value":"checking"},{"op":"is","field":"amount","value":-100},{"op":"isapprox","field":"date","value":{"start":"2026-10-01","frequency":"monthly"}},{"op":"is","field":"date","value":"2026-10-01"}]',
          '[{"op":"link-schedule","value":"ambiguous-date"}]', 0);
        INSERT INTO rules VALUES ('preferred-alias-rule',
          '[{"op":"is","field":"acct","value":"closed"},{"op":"is","field":"account","value":"checking"},{"op":"is","field":"description","value":"gone-map"},{"op":"is","field":"payee","value":"landlord-map"},{"op":"is","field":"amount","value":-100},{"op":"is","field":"date","value":"2026-09-28"}]',
          '[{"op":"link-schedule","value":"preferred-aliases"}]', 0);
        INSERT INTO rules VALUES ('malformed-exact-rule',
          '[{"op":"is","field":"account","value":"checking"},{"op":"is","field":"amount","value":-100},{"op":"is","field":"date","value":{"start":"2026-09-29","frequency":"fortnightly"}}]',
          '[{"op":"link-schedule","value":"malformed-exact"}]', 0);
        INSERT INTO rules VALUES ('malformed-approximate-rule',
          '[{"op":"is","field":"account","value":"checking"},{"op":"is","field":"amount","value":-100},{"op":"isapprox","field":"date","value":{"start":"2026-09-29","frequency":"fortnightly"}}]',
          '[{"op":"link-schedule","value":"malformed-approximate"}]', 0);
        INSERT INTO rules VALUES ('missing-weekend-mode-rule',
          '[{"op":"is","field":"account","value":"checking"},{"op":"is","field":"amount","value":-100},{"op":"isapprox","field":"date","value":{"start":"2026-10-03","frequency":"weekly","skipWeekend":true}}]',
          '[{"op":"link-schedule","value":"missing-weekend-mode"}]', 0);
        INSERT INTO rules VALUES ('empty-link-rule',
          '[{"op":"is","field":"account","value":"checking"},{"op":"is","field":"amount","value":-100},{"op":"is","field":"date","value":"2026-10-01"}]',
          '[]', 0);
        INSERT INTO rules VALUES ('mismatched-link-rule',
          '[{"op":"is","field":"account","value":"checking"},{"op":"is","field":"amount","value":-100},{"op":"is","field":"date","value":"2026-10-01"}]',
          '[{"op":"link-schedule","value":"other"}]', 0);
        INSERT INTO rules VALUES ('missing-link-rule',
          '[{"op":"is","field":"account","value":"checking"},{"op":"is","field":"amount","value":-100},{"op":"is","field":"date","value":"2026-10-01"}]',
          '[{"op":"set","field":"notes","value":"kept"}]', 0);
        INSERT INTO rules VALUES ('duplicate-link-rule',
          '[{"op":"is","field":"account","value":"checking"},{"op":"is","field":"amount","value":-100},{"op":"is","field":"date","value":"2026-10-01"}]',
          '[{"op":"link-schedule","value":"duplicate-link"},{"op":"link-schedule","value":"duplicate-link"}]', 0);
        INSERT INTO rules VALUES ('split-parent-rule',
          '[{"op":"is","field":"account","value":"checking"},{"op":"is","field":"amount","value":-100},{"op":"is","field":"date","value":"2026-09-27"}]',
          '[{"op":"link-schedule","value":"split-parent-paid"}]', 0);
        INSERT INTO rules VALUES ('transfer-rule',
          '[{"op":"is","field":"account","value":"checking"},{"op":"is","field":"amount","value":-100},{"op":"is","field":"date","value":"2026-09-27"}]',
          '[{"op":"link-schedule","value":"transfer-paid"}]', 0);

        INSERT INTO schedules VALUES ('due', 'exact-rule', 'Due', 0, 0, NULL, 1, 0);
        INSERT INTO schedules VALUES ('base-reset', 'exact-rule', 'Reset', 0, 0, NULL, 2, 0);
        INSERT INTO schedules VALUES ('missed', 'approx-rule', 'Missed', 0, 0, NULL, 3, 0);
        INSERT INTO schedules VALUES ('upcoming', 'approx-rule', 'Upcoming', 0, 0, NULL, 4, 0);
        INSERT INTO schedules VALUES ('scheduled', 'range-rule', 'Scheduled', 0, 0, NULL, 5, 0);
        INSERT INTO schedules VALUES ('manual-paid', 'approx-rule', 'Manual Paid', 0, 0, NULL, 6, 0);
        INSERT INTO schedules VALUES ('auto-exact', 'approx-rule', 'Auto', 0, 1, NULL, 7, 0);
        INSERT INTO schedules VALUES ('completed', 'exact-rule', 'Completed', 1, 0, NULL, 8, 0);
        INSERT INTO schedules VALUES ('missing-refs', 'missing-rule-ref', 'Missing refs', 0, 0, NULL, 9, 0);
        INSERT INTO schedules VALUES ('unsupported', 'unsupported-rule', 'Unsupported', 0, 0, NULL, 10, 0);
        INSERT INTO schedules VALUES ('custom-short', 'approx-rule', 'Custom short', 0, 0, '1', 11, 0);
        INSERT INTO schedules VALUES ('skip-safe', 'skip-safe-rule', 'Skip safe', 0, 0, NULL, 12, 0);
        INSERT INTO schedules VALUES ('ambiguous-date', 'ambiguous-date-rule', 'Ambiguous date', 0, 0, NULL, 13, 0);
        INSERT INTO schedules VALUES ('deleted', 'exact-rule', 'Deleted', 0, 0, NULL, 14, 1);
        INSERT INTO schedules VALUES ('preferred-aliases', 'preferred-alias-rule', 'Aliases', 0, 0, NULL, 15, 0);
        INSERT INTO schedules VALUES ('malformed-exact', 'malformed-exact-rule', 'Malformed exact', 0, 0, NULL, 16, 0);
        INSERT INTO schedules VALUES ('malformed-approximate', 'malformed-approximate-rule', 'Malformed approximate', 0, 0, NULL, 17, 0);
        INSERT INTO schedules VALUES ('missing-weekend-mode', 'missing-weekend-mode-rule', 'Weekend', 0, 0, NULL, 18, 0);
        INSERT INTO schedules VALUES ('empty-link', 'empty-link-rule', 'Empty link', 0, 0, NULL, 19, 0);
        INSERT INTO schedules VALUES ('mismatched-link', 'mismatched-link-rule', 'Mismatched link', 0, 0, NULL, 20, 0);
        INSERT INTO schedules VALUES ('missing-link', 'missing-link-rule', 'Missing link', 0, 0, NULL, 21, 0);
        INSERT INTO schedules VALUES ('duplicate-link', 'duplicate-link-rule', 'Duplicate link', 0, 0, NULL, 22, 0);
        INSERT INTO schedules VALUES ('split-parent-paid', 'split-parent-rule', 'Split parent', 0, 0, NULL, 23, 0);
        INSERT INTO schedules VALUES ('transfer-paid', 'transfer-rule', 'Transfer', 0, 0, NULL, 24, 0);
        INSERT INTO schedules VALUES ('duplicate-next', 'exact-rule', 'Duplicate next', 0, 0, NULL, 25, 0);

        INSERT INTO schedules_next_date VALUES ('nd-due', 'due', 20260927, 100, 20261001, 100, 0);
        INSERT INTO schedules_next_date VALUES ('nd-reset', 'base-reset', 20260927, 100, 20261005, 200, 0);
        INSERT INTO schedules_next_date VALUES ('nd-missed', 'missed', 20260920, 100, 20260920, 100, 0);
        INSERT INTO schedules_next_date VALUES ('nd-upcoming', 'upcoming', 20260929, 100, 20260929, 100, 0);
        INSERT INTO schedules_next_date VALUES ('nd-scheduled', 'scheduled', 20261015, 100, 20261015, 100, 0);
        INSERT INTO schedules_next_date VALUES ('nd-manual', 'manual-paid', 20260929, 100, 20260929, 100, 0);
        INSERT INTO schedules_next_date VALUES ('nd-auto', 'auto-exact', 20260929, 100, 20260929, 100, 0);
        INSERT INTO schedules_next_date VALUES ('nd-completed', 'completed', 20260927, 100, 20260927, 100, 0);
        INSERT INTO schedules_next_date VALUES ('nd-missing', 'missing-refs', 20260928, 100, 20260928, 100, 0);
        INSERT INTO schedules_next_date VALUES ('nd-unsupported', 'unsupported', 20260928, 100, 20260928, 100, 0);
        INSERT INTO schedules_next_date VALUES ('nd-custom-short', 'custom-short', 20260929, 100, 20260929, 100, 0);
        INSERT INTO schedules_next_date VALUES ('nd-skip-safe', 'skip-safe', 20261001, 100, 20261001, 100, 0);
        INSERT INTO schedules_next_date VALUES ('nd-ambiguous-date', 'ambiguous-date', 20261001, 100, 20261001, 100, 0);
        INSERT INTO schedules_next_date VALUES ('nd-due-deleted', 'due', 20261010, 100, 20261010, 100, 1);
        INSERT INTO schedules_next_date VALUES ('nd-alias', 'preferred-aliases', 20260928, 100, 20260928, 100, 0);
        INSERT INTO schedules_next_date VALUES ('nd-malformed-exact', 'malformed-exact', 20260929, 100, 20260929, 100, 0);
        INSERT INTO schedules_next_date VALUES ('nd-malformed-approximate', 'malformed-approximate', 20260929, 100, 20260929, 100, 0);
        INSERT INTO schedules_next_date VALUES ('nd-weekend', 'missing-weekend-mode', 20261003, 100, 20261003, 100, 0);
        INSERT INTO schedules_next_date VALUES ('nd-empty-link', 'empty-link', 20261001, 100, 20261001, 100, 0);
        INSERT INTO schedules_next_date VALUES ('nd-mismatched-link', 'mismatched-link', 20261001, 100, 20261001, 100, 0);
        INSERT INTO schedules_next_date VALUES ('nd-missing-link', 'missing-link', 20261001, 100, 20261001, 100, 0);
        INSERT INTO schedules_next_date VALUES ('nd-duplicate-link', 'duplicate-link', 20261001, 100, 20261001, 100, 0);
        INSERT INTO schedules_next_date VALUES ('nd-split-parent', 'split-parent-paid', 20260927, 100, 20260927, 100, 0);
        INSERT INTO schedules_next_date VALUES ('nd-transfer', 'transfer-paid', 20260927, 100, 20260927, 100, 0);
        INSERT INTO schedules_next_date VALUES ('nd-duplicate-a', 'duplicate-next', 20261001, 100, 20261001, 100, 0);
        INSERT INTO schedules_next_date VALUES ('nd-duplicate-b', 'duplicate-next', 20261002, 100, 20261002, 100, 0);

        INSERT INTO transactions
          (id, acct, date, amount, category, tombstone, parent_id, is_parent, schedule)
          VALUES ('manual-payment', 'checking', 20260927, -2500, NULL, 0, NULL, 0, 'manual-paid');
        INSERT INTO transactions
          (id, acct, date, amount, category, tombstone, parent_id, is_parent, schedule)
          VALUES ('early-auto', 'checking', 20260928, -2500, NULL, 0, NULL, 0, 'auto-exact');
        INSERT INTO transactions
          (id, acct, date, amount, category, tombstone, parent_id, is_parent, schedule)
          VALUES ('orphan-upcoming', 'checking', 20260929, -2500, NULL, 0, 'missing-parent', 0, 'upcoming');
        INSERT INTO transactions
          (id, acct, date, amount, category, tombstone, parent_id, is_parent, schedule)
          VALUES ('completed-payment', 'checking', 20260927, -10000, NULL, 0, NULL, 0, 'completed');
        INSERT INTO transactions
          (id, acct, date, amount, category, tombstone, parent_id, is_parent, schedule)
          VALUES ('malformed-exact-early', 'checking', 20260927, -100, NULL, 0, NULL, 0, 'malformed-exact');
        INSERT INTO transactions
          (id, acct, date, amount, category, tombstone, parent_id, is_parent, schedule)
          VALUES ('malformed-approximate-early', 'checking', 20260927, -100, NULL, 0, NULL, 0, 'malformed-approximate');
        INSERT INTO transactions
          (id, acct, date, amount, category, tombstone, parent_id, is_parent, schedule)
          VALUES ('split-parent', 'checking', 20260927, -100, NULL, 0, NULL, 1, 'split-parent-paid');
        INSERT INTO transactions
          (id, acct, date, amount, category, tombstone, parent_id, is_parent, schedule)
          VALUES ('split-child', 'checking', 20260927, -100, NULL, 0, 'split-parent', 0, NULL);
        INSERT INTO transactions
          (id, acct, date, amount, category, tombstone, parent_id, is_parent, schedule, transferred_id)
          VALUES ('transfer-source', 'checking', 20260927, -100, NULL, 0, NULL, 0, NULL, 'transfer-destination');
        INSERT INTO transactions
          (id, acct, date, amount, category, tombstone, parent_id, is_parent, schedule, transferred_id)
          VALUES ('transfer-destination', 'checking', 20260927, 100, NULL, 0, NULL, 0, 'transfer-paid', 'transfer-source');
        """
    }
}
