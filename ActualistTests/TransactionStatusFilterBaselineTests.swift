import Testing
@testable import Actualist

struct TransactionStatusFilterBaselineTests {
    @Test func currentReadsProjectExclusiveStatusesAndNullAsUncleared() async throws {
        let database = try await TransactionStatusFilterTestSupport.database()

        let accountRows = try await TransactionReadSQL.fetchTransactions(accountID: "checking", in: database)
        let statusRows = accountRows.filter { $0.id?.hasPrefix("status-") == true }
        let semantics = Dictionary(uniqueKeysWithValues: statusRows.compactMap { transaction in
            transaction.id.map {
                ($0, TransactionRowSemantics.project(transaction, lookup: TransactionRowLookup()).status)
            }
        })

        #expect(Set(statusRows.compactMap(\.id)) == [
            "status-neither", "status-cleared", "status-reconciled",
            "status-reconciled-uncleared", "status-null",
        ])
        #expect(semantics["status-neither"] == .uncleared)
        #expect(semantics["status-cleared"] == .cleared)
        #expect(semantics["status-reconciled"] == .reconciled)
        #expect(semantics["status-reconciled-uncleared"] == .reconciled)
        #expect(semantics["status-null"] == .uncleared)

        let spendingRows = try await TransactionReadSQL.fetchTransactions(in: database)
        #expect(spendingRows.contains { $0.id == "other-account-row" })
        #expect(!accountRows.contains { $0.id == "other-account-row" })
    }

    @Test func existingUncategorizedReadPreservesMappedSplitTransferAndTombstoneSemantics() async throws {
        let database = try await TransactionStatusFilterTestSupport.database()

        let grouped = try await TransactionReadSQL.fetchTransactions(accountID: "checking", in: database)
        let mixedParent = try #require(grouped.first { $0.id == "mixed-parent" })
        #expect(mixedParent.subtransactions.map(\.id) == [
            "mixed-uncategorized-child", "mixed-categorized-child",
        ])
        #expect(mixedParent.cleared?.boolValue == true)
        #expect(!mixedParent.reconciled)
        #expect(mixedParent.subtransactions[0].cleared?.boolValue == false)
        #expect(mixedParent.subtransactions[0].reconciled == false)
        #expect(mixedParent.subtransactions[1].cleared?.boolValue == true)
        #expect(mixedParent.subtransactions[1].reconciled)

        let reviewRows = try await TransactionReadSQL.fetchUncategorizedTransactions(in: database)
        // "raw-category" maps to NULL and has no live categories row, so the row reads as
        // uncategorized, as Actual's transactions view reads it (category from the mapping,
        // joined to live categories only).
        #expect(reviewRows.compactMap(\.id) == [
            "mapped-null-target",
            "mapped-empty-target",
            "unknown-source-account",
            "mixed-uncategorized-child",
            "ordinary-uncategorized",
            "offbudget-destination-transfer",
        ])
        #expect(!reviewRows.contains { $0.id == "offbudget-source" })
        #expect(!reviewRows.contains { $0.id == "onbudget-transfer" })
        #expect(!reviewRows.contains { $0.id == "mixed-parent" || $0.id == "mixed-categorized-child" })
        #expect(!reviewRows.contains { $0.id == "mixed-tombstoned-child" })
        #expect(!reviewRows.contains { $0.id == "dead-parent" || $0.id == "orphan-of-dead-parent" })
        #expect(!reviewRows.contains { $0.id == "uncategorized-tombstone" })
    }

    @Test func existingSearchPagesInterleavedMatchesBeforeApplyingOffsets() async throws {
        let database = try await TransactionStatusFilterTestSupport.database()

        let first = try await TransactionReadSQL.fetchTransactionPage(
            accountID: "checking",
            matching: "status-search-needle",
            limit: 50,
            in: database
        )
        let second = try await TransactionReadSQL.fetchTransactionPage(
            accountID: "checking",
            matching: "status-search-needle",
            limit: 50,
            offset: 50,
            in: database
        )
        let allAccounts = try await TransactionReadSQL.fetchTransactionPage(
            matching: "status-search-needle",
            limit: 60,
            in: database
        )

        #expect(first.transactions.compactMap(\.id) == (0..<50).map { String(format: "search-match-%03d", $0) })
        #expect(!first.reachedEnd)
        #expect(second.transactions.compactMap(\.id) == (50..<53).map { String(format: "search-match-%03d", $0) })
        #expect(second.reachedEnd)
        #expect(allAccounts.transactions.map(\.id) == (0..<53).map { String(format: "search-match-%03d", $0) })
        #expect(allAccounts.reachedEnd)
        #expect((first.transactions + second.transactions).count == 53)
    }

    @Test func missingStatusColumnsReadAsUncleared() async throws {
        let database = try await TransactionStatusFilterTestSupport.legacyDatabaseWithoutStatusColumns()

        let rows = try await TransactionReadSQL.fetchTransactions(accountID: "checking", in: database)
        let transaction = try #require(rows.first { $0.id == "legacy-no-status" })
        let semantics = TransactionRowSemantics.project(transaction, lookup: TransactionRowLookup())
        let uncleared = try await TransactionReadSQL.fetchTransactionPage(statusFilter: .uncleared, in: database)
        let cleared = try await TransactionReadSQL.fetchTransactionPage(statusFilter: .cleared, in: database)

        #expect(transaction.cleared?.boolValue == false)
        #expect(!transaction.reconciled)
        #expect(semantics.status == .uncleared)
        #expect(uncleared.transactions.map(\.id) == ["legacy-no-status"])
        #expect(cleared.transactions.isEmpty)
    }

    @Test func filteredPagesApplyExclusiveStatusesBeforePagination() async throws {
        let database = try await TransactionStatusFilterTestSupport.database()

        let all = try await TransactionReadSQL.fetchTransactionPage(accountID: "checking", in: database)
        let uncleared = try await TransactionReadSQL.fetchTransactionPage(
            accountID: "checking", statusFilter: .uncleared, in: database
        )
        let cleared = try await TransactionReadSQL.fetchTransactionPage(
            accountID: "checking", statusFilter: .cleared, in: database
        )
        let reconciled = try await TransactionReadSQL.fetchTransactionPage(
            accountID: "checking", statusFilter: .reconciled, in: database
        )

        #expect(all.transactions.contains { $0.id == "status-reconciled" })
        #expect(uncleared.transactions.compactMap(\.id).filter { $0.hasPrefix("status-") } == [
            "status-neither", "status-null",
        ])
        #expect(cleared.transactions.compactMap(\.id).filter { $0.hasPrefix("status-") } == [
            "status-cleared",
        ])
        #expect(reconciled.transactions.compactMap(\.id).filter { $0.hasPrefix("status-") } == [
            "status-reconciled", "status-reconciled-uncleared",
        ])
        #expect(!cleared.transactions.contains { $0.id == "status-reconciled" })
        #expect(uncleared.transactions.first?.id != "other-account-row")

        let flatChildSearch = try await TransactionReadSQL.fetchTransactionPage(
            accountID: "checking", matching: "mixed uncategorized search needle", statusFilter: .uncleared, in: database
        )
        #expect(flatChildSearch.transactions.map(\.id) == ["mixed-uncategorized-child"])
        #expect(flatChildSearch.transactions.first?.subtransactions.isEmpty == true)
    }

    @Test func uncategorizedStatusSelectionUsesEligibleSplitChildrenAndExistingExclusions() async throws {
        let database = try await TransactionStatusFilterTestSupport.database()

        let grouped = try await TransactionReadSQL.fetchTransactionPage(
            accountID: "checking", statusFilter: .uncategorized, in: database
        )
        let spending = try await TransactionReadSQL.fetchTransactionPage(statusFilter: .uncategorized, in: database)
        let search = try await TransactionReadSQL.fetchTransactionPage(
            accountID: "checking", matching: "mixed uncategorized search needle", statusFilter: .uncategorized, in: database
        )

        #expect(grouped.transactions.compactMap(\.id) == [
            "mapped-null-target", "mapped-empty-target", "mixed-parent",
            "ordinary-uncategorized", "offbudget-destination-transfer",
        ])
        #expect(spending.transactions.contains { $0.id == "unknown-source-account" })
        #expect(grouped.transactions.first { $0.id == "mixed-parent" }?.subtransactions.map(\.id) == [
            "mixed-uncategorized-child", "mixed-categorized-child",
        ])
        #expect(search.transactions.map(\.id) == ["mixed-uncategorized-child"])
        #expect(!grouped.transactions.contains { $0.id == "unknown-source-account" })
        #expect(!grouped.transactions.contains { $0.id == "offbudget-source" || $0.id == "onbudget-transfer" })
        #expect(!grouped.transactions.contains { $0.id == "mixed-tombstoned-child" || $0.id == "dead-parent" })
        #expect(!grouped.transactions.contains {
            $0.id == "categorized-only-parent" || $0.id == "dead-only-parent"
        })
    }

    @Test func groupedStatusFiltersSelectMatchingPhysicalRowsBeforeFamilyAssembly() async throws {
        let database = try await TransactionStatusFilterTestSupport.database()

        let unclearedPage = try await TransactionReadSQL.fetchTransactionPage(
            accountID: "checking", limit: 1, statusFilter: .uncleared, in: database
        )
        let unclearedRemainder = try await TransactionReadSQL.fetchTransactionPage(
            accountID: "checking", limit: 500, offset: unclearedPage.nextOffset, statusFilter: .uncleared, in: database
        )
        let unclearedAll = try await TransactionReadSQL.fetchTransactionPage(
            accountID: "checking", statusFilter: .uncleared, in: database
        )
        let clearedPage = try await TransactionReadSQL.fetchTransactionPage(
            accountID: "checking", limit: 1, statusFilter: .cleared, in: database
        )
        let clearedRemainder = try await TransactionReadSQL.fetchTransactionPage(
            accountID: "checking", limit: 500, offset: clearedPage.nextOffset, statusFilter: .cleared, in: database
        )
        let clearedAll = try await TransactionReadSQL.fetchTransactionPage(
            accountID: "checking", statusFilter: .cleared, in: database
        )

        #expect(unclearedRemainder.reachedEnd)
        #expect(clearedRemainder.reachedEnd)
        #expect((unclearedPage.transactions + unclearedRemainder.transactions).map(\.id) == unclearedAll.transactions.map(\.id))
        #expect((clearedPage.transactions + clearedRemainder.transactions).map(\.id) == clearedAll.transactions.map(\.id))
        // Pinned Actual's grouped executor reserves its parent-only fast path for
        // account/date predicates. Status predicates therefore match physical
        // children first and then attach their complete live family.
        let unclearedParent = try #require(unclearedAll.transactions.first { $0.id == "mixed-parent" })
        #expect(unclearedParent.subtransactions.map(\.id) == [
            "mixed-uncategorized-child", "mixed-categorized-child",
        ])
        let clearedParent = try #require(clearedAll.transactions.first { $0.id == "mixed-parent" })
        #expect(clearedParent.subtransactions.map(\.id) == [
            "mixed-uncategorized-child", "mixed-categorized-child",
        ])
        #expect(clearedAll.nextOffset == clearedAll.transactions.count)
        #expect(unclearedAll.nextOffset == unclearedAll.transactions.count)

        let unclearedTyped = try await TransactionQuerySQL.fetchTransactionQueryPage(
            scope: .account("checking"),
            query: TransactionFeedQuery(status: .uncleared),
            in: database
        )
        let clearedTyped = try await TransactionQuerySQL.fetchTransactionQueryPage(
            scope: .account("checking"),
            query: TransactionFeedQuery(status: .cleared),
            in: database
        )
        let reconciledTyped = try await TransactionQuerySQL.fetchTransactionQueryPage(
            scope: .account("checking"),
            query: TransactionFeedQuery(status: .reconciled),
            in: database
        )
        #expect(unclearedTyped.matchingTransactionIDs.contains("mixed-uncategorized-child"))
        #expect(unclearedTyped.attachedContextTransactionIDs.contains("mixed-parent"))
        #expect(clearedTyped.matchingTransactionIDs.contains("mixed-parent"))
        #expect(clearedTyped.attachedContextTransactionIDs.contains("mixed-uncategorized-child"))
        #expect(reconciledTyped.matchingTransactionIDs.contains("mixed-categorized-child"))
        #expect(reconciledTyped.attachedContextTransactionIDs.contains("mixed-parent"))

        let groupedChildSearch = try await TransactionReadSQL.fetchTransactionPage(
            accountID: "checking",
            matching: "mixed uncategorized search needle",
            splits: .grouped,
            statusFilter: .uncleared,
            in: database
        )
        #expect(groupedChildSearch.transactions.map(\.id) == ["mixed-parent"])
    }

    @Test func searchFilterPagesAndOffsetsCountOnlyMatchingRowsNotAttachedContext() async throws {
        let database = try await TransactionStatusFilterTestSupport.database()

        let first = try await TransactionReadSQL.fetchTransactionPage(
            accountID: "checking", matching: "status-search-needle", limit: 50,
            statusFilter: .uncleared,
            in: database
        )
        let second = try await TransactionReadSQL.fetchTransactionPage(
            accountID: "checking", matching: "status-search-needle", limit: 50,
            offset: first.nextOffset, statusFilter: .uncleared, in: database
        )
        let parentMatch = try await TransactionReadSQL.fetchTransactionPage(
            accountID: "checking", matching: "split parent", limit: 1, statusFilter: .cleared, in: database
        )

        #expect(first.transactions.map(\.id) == (0..<50).map { String(format: "search-match-%03d", $0) })
        #expect(first.nextOffset == 50)
        #expect(!first.reachedEnd)
        #expect(second.transactions.map(\.id) == (50..<53).map { String(format: "search-match-%03d", $0) })
        #expect(second.nextOffset == 53)
        #expect(second.reachedEnd)
        #expect(parentMatch.transactions.map(\.id) == ["mixed-parent"])
        #expect(parentMatch.transactions.first?.subtransactions.count == 2)
        #expect(parentMatch.nextOffset == 1)
    }
}
