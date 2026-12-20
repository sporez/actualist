import Foundation
import GRDB
import Security
import SwiftUI
import Testing
import ZIPFoundation
@testable import Actualist

extension LocalFirstActualStoreTests {
    @Test func assignCategoryBudgetLocallyRefreshesBudgetMonth() async throws {
        let store = try await makeOpenedWritableStore()
        var didAssign = false

        let loaded = try #require(await store.budget.assignCategoryBudgetAndRefresh(expectedMode: nil,
            categoryID: "groceries",
            budgeted: 62_500,
            budgetID: "group-1",
            month: "2026-07"
        ) {
            didAssign = true
        })

        let groceries = try #require(loaded.month.categoryGroups.flatMap(\.categories).first { $0.id == "groceries" })
        let reloaded = try await store.budgetMonth(budgetID: "group-1", selectedMonth: "2026-07")
        let reloadedGroceries = try #require(reloaded.month.categoryGroups.flatMap(\.categories).first { $0.id == "groceries" })

        #expect(didAssign)
        #expect(groceries.budgeted == 62_500)
        #expect(groceries.spent == -12_345)
        #expect(groceries.balance == 50_155)
        #expect(loaded.month.totalBudgeted == 62_500)
        #expect(loaded.month.toBudget == -62_500)
        #expect(reloadedGroceries.budgeted == 62_500)
        #expect(try await store.pendingLocalSyncMessageCount(budgetID: "group-1") > 0)

        let database = try store.requireDatabase(for: "group-1")
        let earlier = try await parkedRead(.availableMonths, on: store, read: {
            try await store.budget.currentBudgetMonth(budgetID: "group-1", preferredMonth: "2026-07")
        }) {
            _ = try await store.budgetMonth(budgetID: "group-1", selectedMonth: "2026-08")
        }
        #expect(try earlier.get().selectedMonth == "2026-07")
        #expect(store.cachedBudgetMonth(budgetID: "group-1")?.selectedMonth == "2026-08")

        let eligible = try await parkedRead(.budgetMonth, on: store, read: {
            try await store.budgetMonth(budgetID: "group-1", selectedMonth: "2026-07")
        }) {
            store.seams.readPublicationHook = { site in
                if site == .budgetMonth { withUnsafeCurrentTask { $0?.cancel() } }
            }
            let failed = Task { try await store.budgetMonth(budgetID: "group-1", selectedMonth: "2026-09") }
            await #expect(throws: CancellationError.self) { try await failed.value }
            store.seams.readPublicationHook = nil
        }
        #expect(try eligible.get().month == store.cachedBudgetMonth(budgetID: "group-1")?.month)

        let overtaken = try await parkedRead(.budgetMonth, on: store, read: {
            try await store.budgetMonth(budgetID: "group-1", selectedMonth: "2026-07")
        }) {
            try await assignGroceries(store, budgeted: 64_000)
        }
        let fresh = try await BudgetMonthSQL.fetchBudgetSnapshot(month: "2026-07", in: database)
        #expect(try overtaken.get().month == fresh.month)
        #expect(store.cachedBudgetMonth(budgetID: "group-1")?.month == fresh.month)
    }

    /// Park either the attached cache refresh or the no-op's direct selection.
    /// An older write must not even reserve a ticket in the reopened file.
    func expectPendingMonthAfterReopen(
        _ bundle: OpenedWritableStoreBundle,
        write: @escaping @MainActor () async throws -> LoadedBudgetMonth?
    ) async throws {
        let store = bundle.store
        _ = try await store.budgetMonth(budgetID: "group-1", selectedMonth: "2026-07")
        var ticket = 0
        let result = try await parkedRead(.budgetMonth, on: store, read: write) {
            try await reopenSameBudget(bundle)
            _ = try await store.budgetMonth(budgetID: "group-1", selectedMonth: "2026-09")
            let opening = try #require(store.session)
            ticket = store.budget.beginSelection(in: opening).ticket
        }
        #expect(try result.get() == nil)
        let replacement = try #require(store.session)
        #expect(replacement.budgetMonth.loaded?.selectedMonth == "2026-09")
        #expect(store.budget.beginSelection(in: replacement).ticket == ticket + 1)
    }

    @Test func categoryCarryoverPersistsForwardFromTheSelectedMonth() async throws {
        let bundle = try await makeOpenedWritableStoreBundle()
        let store = bundle.store
        var didSetCarryover = false

        let loaded = try #require(await store.budget.setCategoryCarryoverAndRefresh(expectedMode: nil,
            categoryID: "utilities",
            carryover: true,
            budgetID: "group-1",
            startMonth: "2026-07"
        ) {
            didSetCarryover = true
        })

        let julyUtilities = try #require(
            loaded.month.categoryGroups.flatMap(\.categories).first { $0.id == "utilities" }
        )
        let august = try await store.budgetMonth(
            budgetID: "group-1",
            selectedMonth: "2026-08"
        )
        let augustUtilities = try #require(
            august.month.categoryGroups.flatMap(\.categories).first { $0.id == "utilities" }
        )

        #expect(didSetCarryover)
        #expect(julyUtilities.carryover)
        #expect(augustUtilities.carryover)

        try await expectPendingMonthAfterReopen(bundle) {
            try await store.budget.setCategoryCarryoverAndRefresh(
                categoryID: "utilities", carryover: false, budgetID: "group-1", startMonth: "2026-08"
            ) {}
        }

        let reloadedJuly = try await store.budgetMonth(
            budgetID: "group-1",
            selectedMonth: "2026-07"
        )
        let reloadedAugust = try await store.budgetMonth(
            budgetID: "group-1",
            selectedMonth: "2026-08"
        )
        let reloadedJulyUtilities = try #require(
            reloadedJuly.month.categoryGroups.flatMap(\.categories).first { $0.id == "utilities" }
        )
        let reloadedAugustUtilities = try #require(
            reloadedAugust.month.categoryGroups.flatMap(\.categories).first { $0.id == "utilities" }
        )

        #expect(reloadedJulyUtilities.carryover)
        #expect(!reloadedAugustUtilities.carryover)
        #expect(try await store.pendingLocalSyncMessageCount(budgetID: "group-1") > 0)
    }

    @Test func allExpenseCategoryCarryoverIncludesHiddenAndLeavesIncomeUnchanged() async throws {
        let bundle = try await makeOpenedWritableStoreBundle(additionalFixtureSQL: """
            UPDATE categories SET hidden = 1 WHERE id = 'utilities';
            INSERT INTO category_groups VALUES ('income-group', 'Income', 1, 0, 0, 2);
            INSERT INTO categories (id, name, cat_group, is_income, hidden, tombstone, sort_order, goal_def)
                VALUES ('salary', 'Salary', 'income-group', 1, 0, 0, 1, NULL);
            INSERT INTO category_mapping VALUES ('salary', 'salary');
            INSERT INTO zero_budgets VALUES (202607, 'salary', 0, 0);
            """)
        let store = bundle.store
        let july = try #require(await store.budget.setAllExpenseCategoryCarryoverAndRefresh(expectedMode: nil,
            carryover: true,
            budgetID: "group-1",
            startMonth: "2026-07"
        ))
        let julyCategories = Dictionary(
            uniqueKeysWithValues: july.month.categoryGroups
                .flatMap(\.categories)
                .map { ($0.id, $0) }
        )

        #expect(julyCategories["groceries"]?.carryover == true)
        #expect(julyCategories["utilities"]?.carryover == true)
        #expect(julyCategories["salary"]?.carryover == false)

        try await expectPendingMonthAfterReopen(bundle) {
            try await store.budget.setAllExpenseCategoryCarryoverAndRefresh(
                carryover: false, budgetID: "group-1", startMonth: "2026-08"
            )
        }
        let reloadedJuly = try await store.budgetMonth(
            budgetID: "group-1",
            selectedMonth: "2026-07"
        )
        let august = try await store.budgetMonth(
            budgetID: "group-1",
            selectedMonth: "2026-08"
        )
        let julyByID = Dictionary(
            uniqueKeysWithValues: reloadedJuly.month.categoryGroups
                .flatMap(\.categories)
                .map { ($0.id, $0) }
        )
        let augustByID = Dictionary(
            uniqueKeysWithValues: august.month.categoryGroups
                .flatMap(\.categories)
                .map { ($0.id, $0) }
        )

        #expect(julyByID["utilities"]?.carryover == true)
        #expect(augustByID["groceries"]?.carryover == false)
        #expect(augustByID["utilities"]?.carryover == false)
        #expect(augustByID["salary"]?.carryover == false)
        #expect(try await store.pendingLocalSyncMessageCount(budgetID: "group-1") > 0)

        // Settings must not recover the old month in a new opening of the same file.
        let model = BulkCategoryCarryoverViewModel()
        await model.load(budgetID: "group-1", preferredMonth: "2026-07", repository: store.budget)
        try #require(model.status?.canDisableAll == true)
        let retired = try await parkedRead(.budgetMonth, on: store, read: {
            await model.setAll(
                carryover: false, budgetID: "group-1",
                opening: BudgetActionOpening { store.budgetSessionGeneration }, repository: store.budget
            )
        }) {
            try await reopenSameBudget(bundle)
            _ = try await store.budgetMonth(budgetID: "group-1", selectedMonth: "2026-09")
        }
        try retired.get()
        #expect(!model.isApplying)
        #expect(model.errorMessage == nil)
        #expect(store.session?.budgetMonth.loaded?.selectedMonth == "2026-09")
    }

    @Test func allExpenseCategoryCarryoverUsesTrackingBudgetStorage() async throws {
        let store = try await makeOpenedWritableStore(additionalFixtureSQL: """
            CREATE TABLE preferences (id TEXT PRIMARY KEY, value TEXT);
            INSERT INTO preferences VALUES ('budgetType', 'tracking');
            CREATE TABLE reflect_budgets (
                id TEXT PRIMARY KEY,
                month INTEGER,
                category TEXT,
                amount INTEGER,
                carryover INTEGER,
                goal INTEGER,
                long_goal INTEGER
            );
            INSERT INTO reflect_budgets VALUES ('202607-groceries', 202607, 'groceries', 50000, 0, NULL, NULL);
            """)

        let loaded = try #require(await store.budget.setAllExpenseCategoryCarryoverAndRefresh(expectedMode: nil,
            carryover: true,
            budgetID: "group-1",
            startMonth: "2026-07"
        ))
        let categories = loaded.month.categoryGroups.flatMap(\.categories)
        let database = try #require(store.database)
        let carryoverMessages = try await database.pendingLocalSyncMessages()
            .map(\.message)
            .filter { $0.column == "carryover" }

        #expect(loaded.isTrackingBudget)
        #expect(categories.filter { !$0.isIncome }.allSatisfy { $0.carryover })
        #expect(!carryoverMessages.isEmpty)
        #expect(carryoverMessages.allSatisfy { $0.dataset == "reflect_budgets" })
    }

    @Test func moveMoneyLocallyMovesBudgetBetweenCategories() async throws {
        let store = try await makeOpenedWritableStore()
        var didMove = false

        let loaded = try #require(await store.budget.moveMoneyAndRefresh(expectedMode: nil,
            command: BudgetMoveMoneyCommand(
                fromCategoryID: "groceries",
                toCategoryID: "utilities",
                amount: 10_000
            ),
            budgetID: "group-1",
            month: "2026-07"
        ) {
            didMove = true
        })

        let categories = Dictionary(uniqueKeysWithValues: loaded.month.categoryGroups.flatMap(\.categories).map { ($0.id, $0) })
        let groceries = try #require(categories["groceries"])
        let utilities = try #require(categories["utilities"])

        #expect(didMove)
        #expect(groceries.budgeted == 40_000)
        #expect(groceries.balance == 27_655)
        #expect(utilities.budgeted == 10_000)
        #expect(utilities.balance == 10_000)
        #expect(loaded.month.totalBudgeted == 50_000)
        #expect(loaded.month.toBudget == -50_000)
    }

    @Test func moveMoneyLocallyCoversOverspentCategory() async throws {
        let store = try await makeOpenedWritableStore()
        let overspend = TransactionDraft(
            accountID: "checking",
            date: try makeDate(year: 2026, month: 7, day: 12),
            amountMinorUnits: -10_000,
            payeeID: "coffee",
            payeeName: "Coffee Shop",
            categoryID: "utilities",
            notes: nil,
            cleared: false,
            isTransfer: false
        )
        _ = try await store.transactions.createTransactionAndRefresh(overspend, budgetID: "group-1") {}
        let before = try await store.budgetMonth(budgetID: "group-1", selectedMonth: "2026-07")
        let beforeUtilities = try #require(before.month.categoryGroups.flatMap(\.categories).first { $0.id == "utilities" })

        let loaded = try #require(await store.budget.moveMoneyAndRefresh(expectedMode: nil,
            command: BudgetMoveMoneyCommand(
                fromCategoryID: "groceries",
                toCategoryID: "utilities",
                amount: 10_000
            ),
            budgetID: "group-1",
            month: "2026-07"
        ) {})

        let utilities = try #require(loaded.month.categoryGroups.flatMap(\.categories).first { $0.id == "utilities" })

        #expect(beforeUtilities.balance == -10_000)
        #expect(before.alerts.contains { $0.kind == "overspending" })
        #expect(utilities.budgeted == 10_000)
        #expect(utilities.balance == 0)
        #expect(!loaded.alerts.contains { $0.kind == "overspending" })
    }

    @Test func applyCategoryTemplateSetsFixedSimpleAmount() async throws {
        let store = try await makeOpenedWritableStore()
        let loaded = try #require(await store.budget.applyBudgetTemplateAndRefresh(expectedMode: nil,
            command: .category("utilities"),
            budgetID: "group-1",
            month: "2026-07"
        ) {})

        let utilities = try #require(loaded.month.categoryGroups.flatMap(\.categories).first { $0.id == "utilities" })
        let database = try #require(store.database)
        let pendingMessages = try await database.pendingLocalSyncMessages().map(\.message)
        let utilityBudgetMessages = pendingMessages.filter {
            $0.dataset == "zero_budgets" && $0.row == "202607-utilities"
        }
        #expect(utilities.budgeted == 30_000)
        // The row exists in the fixture, so only its amount is written.
        #expect(utilityBudgetMessages.map(\.column) == ["amount"])
        #expect(utilityBudgetMessages.map(\.serializedValue) == ["N:30000"])

        let bundle = try await makeOpenedWritableStoreBundle()
        try await expectPendingMonthAfterReopen(bundle) {
            try await bundle.store.budget.applyBudgetTemplateAndRefresh(
                command: .category("utilities"), budgetID: "group-1", month: "2026-07"
            ) {}
        }
        let july = try await bundle.store.readBudgetMonth(budgetID: "group-1", month: "2026-07")
        #expect(july.month.categoryGroups.flatMap(\.categories).first { $0.id == "utilities" }?.budgeted == 30_000)
    }

    @Test func applyMonthTemplateFillEmptyOnlyFillsUnbudgetedAndSkipsUnsupported() async throws {
        let store = try await makeOpenedWritableStore()
        // Budgeted categories are skipped, even when their template is unsupported.
        _ = try await store.budget.assignCategoryBudgetAndRefresh(expectedMode: nil,
            categoryID: "dining",
            budgeted: 5_000,
            budgetID: "group-1",
            month: "2026-07"
        ) {}
        let loaded = try #require(await store.budget.applyBudgetTemplateAndRefresh(expectedMode: nil,
            command: .fillEmpty,
            budgetID: "group-1",
            month: "2026-07"
        ) {})

        let categories = loaded.month.categoryGroups.flatMap(\.categories)
        let groceries = try #require(categories.first { $0.id == "groceries" })
        let utilities = try #require(categories.first { $0.id == "utilities" })
        let dining = try #require(categories.first { $0.id == "dining" })

        #expect(utilities.budgeted == 30_000)
        #expect(groceries.budgeted == 50_000)
        #expect(dining.budgeted == 5_000)
    }

    @Test func applyMonthTemplateOverwriteRefusesUnsupportedTemplate() async throws {
        let store = try await makeOpenedWritableStore()
        await #expect(throws: LocalFirstError.self) {
            _ = try await store.budget.applyBudgetTemplateAndRefresh(expectedMode: nil,
                command: .overwrite,
                budgetID: "group-1",
                month: "2026-07"
            ) {}
        }
        let month = try await store.budgetMonth(budgetID: "group-1", selectedMonth: "2026-07")
        let utilities = try #require(month.month.categoryGroups.flatMap(\.categories).first { $0.id == "utilities" })
        #expect(utilities.budgeted == 0)
    }

    @Test func applyCategoryTemplateRefusesUnsupportedTargetedCategory() async throws {
        let store = try await makeOpenedWritableStore()
        await #expect(throws: LocalFirstError.self) {
            _ = try await store.budget.applyBudgetTemplateAndRefresh(expectedMode: nil,
                command: .category("dining"),
                budgetID: "group-1",
                month: "2026-07"
            ) {}
        }
    }
}
