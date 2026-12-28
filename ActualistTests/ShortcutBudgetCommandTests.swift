import Foundation
import Testing
@testable import Actualist

@MainActor
struct ShortcutBudgetCommandTests {
    private let fixtures = LocalFirstActualStoreTests()

    private func makeSession() async throws -> ShortcutsBudgetSession {
        let bundle = try await fixtures.makeOpenedWritableStoreBundle()
        return ShortcutsBudgetSession(appState: try fixtures.makeAppState(for: bundle))
    }

    @Test func assignSetsBudgetedAmount() async throws {
        let session = try await makeSession()
        let category = try await ShortcutBudgetCommand.assign(
            categoryID: "groceries",
            amountMinorUnits: 62_500,
            month: "2026-07",
            session: session
        )
        #expect(try ShortcutMoney.minorUnits(from: category.budgeted!) == 62_500)
    }

    @Test func addToUsesCurrentPlusDelta() async throws {
        let session = try await makeSession()
        let before = try await session.category(id: "groceries", month: "2026-07")
        let beforeBudgeted = try ShortcutMoney.minorUnits(from: before.budgeted!)
        let after = try await ShortcutBudgetCommand.add(
            categoryID: "groceries",
            amountMinorUnits: 5_000,
            month: "2026-07",
            session: session
        )
        #expect(try ShortcutMoney.minorUnits(from: after.budgeted!) == beforeBudgeted + 5_000)
    }

    // Oracle gap: only Shortcuts add a delta to the budgeted amount; the oracle has no such command.
    @Test func addRejectsATotalThatOverflowsOrExceedsTheMaximum() async throws {
        let session = try await makeSession()
        let before = try await session.category(id: "groceries", month: "2026-07")
        for delta in [Int.max, Money.maximumUserAmountMinorUnits + 1] {
            await #expect(throws: ShortcutsError.amountInvalid) {
                _ = try await ShortcutBudgetCommand.add(
                    categoryID: "groceries", amountMinorUnits: delta, month: "2026-07", session: session
                )
            }
        }
        let after = try await session.category(id: "groceries", month: "2026-07")
        #expect(after.budgeted?.amount == before.budgeted?.amount)
    }

    // Oracle gap: a Shortcut may resume after the same file has been reopened.
    @Test func replacementBetweenReadAndAssignmentLeavesBudgetUnchanged() async throws {
        let bundle = try await fixtures.makeOpenedWritableStoreBundle()
        let state = try fixtures.makeAppState(for: bundle)
        let session = ShortcutsBudgetSession(appState: state)
        let before = try await session.category(id: "groceries", month: "2026-07")
        let entered = TestLatch()
        let release = TestLatch()
        bundle.store.seams.userActionBeforeCommitHook = {
            entered.trip()
            #expect(await release.wait(timeout: TestWait.defaultTimeout))
        }
        let command = Task {
            try await ShortcutBudgetCommand.add(
                categoryID: "groceries", amountMinorUnits: 100, month: "2026-07", session: session
            )
        }
        defer { release.trip() }
        #expect(await entered.wait(timeout: TestWait.defaultTimeout) { release.trip() })
        let queued = Task {
            try await ShortcutBudgetCommand.createAccount(name: "Queued", offBudget: false, session: session)
        }
        await runQueuedMainActorWork()
        #expect(session.queuedWriteCount == 1)
        try await fixtures.reopenSameBudget(bundle)
        release.trip()
        let queuedResult = await queued.result
        #expect(throws: ShortcutsError.budgetBusy) { try queuedResult.get() }
        let result = await command.result
        #expect(throws: ShortcutsError.budgetBusy) { try result.get() }
        let after = try await session.category(id: "groceries", month: "2026-07")
        #expect(after.budgeted?.amount == before.budgeted?.amount)
        #expect(try await bundle.store.history.recentBudgetActions(budgetID: "group-1").isEmpty)
        #expect(try await bundle.store.pendingLocalSyncMessageCount(budgetID: "group-1") == 0)
    }

    @Test func moveMoneyToAndFromReadyToAssign() async throws {
        let session = try await makeSession()
        _ = try await ShortcutBudgetCommand.assign(
            categoryID: "groceries",
            amountMinorUnits: 10_000,
            month: "2026-07",
            session: session
        )
        let moved = try await ShortcutBudgetCommand.move(
            fromCategoryID: "groceries",
            toCategoryID: nil,
            amountMinorUnits: 2_000,
            month: "2026-07",
            session: session
        )
        #expect(try ShortcutMoney.minorUnits(from: moved.category.budgeted!) == 8_000)

        // A move from To Budget is limited to what To Budget has, floored at zero.
        let toBudget = try await session.loadedMonth(preferred: "2026-07").month.toBudget
        let returned = try await ShortcutBudgetCommand.move(
            fromCategoryID: nil,
            toCategoryID: "groceries",
            amountMinorUnits: 1_000,
            month: "2026-07",
            session: session
        )
        #expect(try ShortcutMoney.minorUnits(from: returned.category.budgeted!) == 8_000 + max(min(1_000, toBudget), 0))
    }

    // Oracle gap: Actual's budget replay has no Shortcuts confirmation.
    @Test(arguments: [0, 1_250])
    func moveConfirmsOnlyWhatWasAvailable(_ available: Int) async throws {
        let session = try await makeSession()
        let month = "2026-07"
        let before = try await session.loadedMonth(preferred: month)
        let start = 50_000 + before.month.toBudget - available
        _ = try await ShortcutBudgetCommand.assign(
            categoryID: "groceries", amountMinorUnits: start, month: month, session: session
        )
        try #require(try await session.loadedMonth(preferred: month).month.toBudget == available)
        let result = try await ShortcutBudgetCommand.move(
            fromCategoryID: nil, toCategoryID: "groceries", amountMinorUnits: 5_000, month: month, session: session
        )
        let saved = try await session.category(id: "groceries", month: month)
        #expect(saved.budgeted?.amount == before.currency.displayAmount(fromMinorUnits: start + available))
        let expected = available == 0
            ? "Nothing was moved. There is no money available in To Budget."
            : "Moved \(before.currency.formatted(available))."
        #expect(String(localized: result.confirmation) == expected)
    }

    @Test func applyTemplateAndCarryoverUseExistingStoreMethods() async throws {
        let session = try await makeSession()
        _ = try await ShortcutBudgetCommand.applyTemplate(
            mode: .fillEmpty,
            categoryID: "groceries",
            month: "2026-07",
            session: session
        )
        let category = try await ShortcutBudgetCommand.setCarryover(
            categoryID: "utilities",
            enabled: true,
            startMonth: "2026-07",
            session: session
        )
        #expect(category.carryover)

        let store = try await session.prepare().store
        let cache = try #require(store.session?.budgetMonth)
        let generation = cache.readGeneration
        store.seams.readPublicationHook = { site in
            if site == .budgetMonth, cache.readGeneration != generation {
                withUnsafeCurrentTask { $0?.cancel() }
            }
        }
        defer { store.seams.readPublicationHook = nil }
        let pending = Task {
            try await ShortcutBudgetCommand.setCarryover(
                categoryID: "utilities", enabled: false, startMonth: "2026-07", session: session
            )
        }
        let fallback = try await pending.value
        #expect(pending.isCancelled)
        #expect(!fallback.carryover)
        #expect(fallback.balance == nil)
    }

    @Test func createPayeeAndAccountReturnEntities() async throws {
        let bundle = try await fixtures.makeOpenedWritableStoreBundle()
        let session = ShortcutsBudgetSession(appState: try fixtures.makeAppState(for: bundle))
        let payee = try await ShortcutBudgetCommand.createPayee(name: "New Cafe", session: session)
        #expect(payee.name == "New Cafe")
        #expect(!payee.isTransfer)

        let listed = try await session.payees(includeTransfers: true)
        #expect(listed.first { $0.id == payee.id }?.name == payee.name)

        // Retire the opening during the postcommit reload. The receipt is still usable.
        let result = try await fixtures.parkedRead(.accounts, on: bundle.store, read: {
            try await ShortcutBudgetCommand.createAccount(name: "Cash", offBudget: true, session: session)
        }, whileParked: {
            try await fixtures.reopenSameBudget(bundle)
        })
        let account = try result.get()
        #expect(account.balance == nil)
        #expect(try await session.account(id: account.id).name == account.name)
        #expect(account.name == "Cash")
        #expect(account.offBudget)
    }

    @Test func emptyCreateNamesAndReadyToAssignOnlyMoveFailCleanly() async throws {
        let session = try await makeSession()
        await #expect(throws: ShortcutsError.invalidName) {
            _ = try await ShortcutBudgetCommand.createPayee(name: "   ", session: session)
        }
        await #expect(throws: ShortcutsError.invalidName) {
            _ = try await ShortcutBudgetCommand.createAccount(
                name: "",
                offBudget: false,
                session: session
            )
        }
        await #expect(throws: ShortcutsError.categoryNotFound) {
            _ = try await ShortcutBudgetCommand.move(
                fromCategoryID: nil,
                toCategoryID: nil,
                amountMinorUnits: 1_000,
                month: "2026-07",
                session: session
            )
        }
    }
}
