import Foundation
import GRDB
import Synchronization
import Testing
@testable import Actualist

/// One-tap regressions that need the real store, its guarded SQLite writes,
/// and view-model state transitions in the same test.
extension LocalFirstActualStoreTests {
    // The status oracle cannot see ordered result rows, saved IDs or the retry summary.
    @Test(arguments: [false, true])
    func oneTapSavesOnlyTheReadableAccount(unreadableFirst: Bool) async throws {
        let saved = unreadableFirst ? "savings" : "checking"
        let blocked = unreadableFirst ? "checking" : "savings"
        let firstRemote = oneTapRemoteAccount(id: "one-tap-1", name: "Checking")
        let secondRemote = oneTapRemoteAccount(id: "one-tap-2", name: "Savings")
        let transport = StubSimpleFINTransport(response: SimpleFINTransactionsResponse(
            downloads: [
                firstRemote.accountID: oneTapDownload(transactions: [
                    oneTapTransaction(
                        id: "valid-sibling",
                        remoteAccountID: firstRemote.accountID,
                        amount: "-4.00"
                    )
                ]),
                secondRemote.accountID: oneTapDownload(transactions: [
                    oneTapTransaction(
                        id: "unreadable-sibling",
                        remoteAccountID: secondRemote.accountID,
                        amount: nil
                    ),
                    oneTapTransaction(
                        id: "foreign-currency-sibling",
                        remoteAccountID: secondRemote.accountID,
                        amount: "-7.00",
                        currency: "EUR"
                    )
                ])
            ],
            errorType: nil,
            errorCode: nil
        ))
        let (model, bundle) = try await makeOneTapModel(
            transport: transport,
            links: [(saved, firstRemote), (blocked, secondRemote)]
        )

        await model.syncAll()

        #expect(model.phase == .ready && model.canSyncAll)
        #expect(model.resultLines.map(\.id) == ["checking", "savings"])
        let validLine = try #require(model.resultLines.first { $0.id == saved })
        #expect(validLine.addedCount == 1)
        #expect(validLine.problemCount == 0 && validLine.statusText == nil)
        let blockedLine = try #require(model.resultLines.first { $0.id == blocked })
        #expect(blockedLine.addedCount == 0 && blockedLine.statusText == "Not saved")
        // A row in another currency is not a problem, as in Actual.
        #expect(blockedLine.problemCount == 1)
        #expect(blockedLine.problemSummary?.contains("Unreadable amount") == true)
        #expect(model.lastRun?.summary == "1 of 2 accounts synced\n1 added · 1 needs attention")
        #expect(try financialIDs(in: bundle) == ["valid-sibling"])
        #expect((await transport.transactionsRequests).count == 1)

        await model.syncAll()
        #expect(model.resultLines.map(\.id) == [blocked])
        #expect(model.lastRun?.summary == "1 of 2 accounts synced\nNo changes · 1 needs attention")
        #expect(try financialIDs(in: bundle) == ["valid-sibling"])

        // With only the unreadable account left, keep the actionable failure.
        try await bundle.store.bankSync.unlinkBankAccount(saved, budgetID: "group-1")
        await model.load()
        await model.syncAll()
        #expect(model.failureMessage?.contains("Some bank transactions could not be read") == true)
        #expect(model.lastRun?.summary == "No accounts synced\n1 needs attention")
        #expect(model.resultLines.map(\.id) == [blocked])
        #expect(try financialIDs(in: bundle) == ["valid-sibling"])
    }

    @Test func oneTapAppliesValidAccountAndReportsProviderErrorSiblingAsSkipped() async throws {
        let firstRemote = oneTapRemoteAccount(id: "one-tap-1", name: "Checking")
        let secondRemote = oneTapRemoteAccount(id: "one-tap-2", name: "Savings")
        let transport = StubSimpleFINTransport(response: SimpleFINTransactionsResponse(
            downloads: [
                firstRemote.accountID: oneTapDownload(transactions: [
                    oneTapTransaction(
                        id: "provider-valid",
                        remoteAccountID: firstRemote.accountID,
                        amount: "-4.00"
                    )
                ]),
                secondRemote.accountID: oneTapDownload(
                    transactions: [
                        oneTapTransaction(
                            id: "provider-row-must-not-save",
                            remoteAccountID: secondRemote.accountID,
                            amount: "-9.00"
                        )
                    ],
                    errorCode: "TIMED_OUT"
                )
            ],
            errorType: nil,
            errorCode: nil
        ))
        let (model, bundle) = try await makeOneTapModel(
            transport: transport,
            links: [("checking", firstRemote), ("savings", secondRemote)]
        )

        await model.syncAll()

        #expect(model.phase == .ready)
        #expect(model.lastRun?.summary == "1 of 2 accounts synced\n1 added · 1 needs attention")
        #expect(model.resultLines.map(\.id) == ["checking"])
        #expect(model.accountLines.first { $0.id == "savings" }?.statusText == "Timed out")
        #expect(try financialIDs(in: bundle) == ["provider-valid"])
    }

    @Test func oneTapAllProviderErrorsNeverClaimsEverythingMatches() async throws {
        let remote = oneTapRemoteAccount(id: "one-tap-error", name: "Savings")
        let transport = StubSimpleFINTransport(response: SimpleFINTransactionsResponse(
            downloads: [
                remote.accountID: oneTapDownload(
                    transactions: [],
                    errorCode: "ACCOUNT_NEEDS_ATTENTION"
                )
            ],
            errorType: nil,
            errorCode: nil
        ))
        let (model, bundle) = try await makeOneTapModel(
            transport: transport,
            links: [("savings", remote)]
        )

        await model.syncAll()

        #expect(model.phase == .ready)
        #expect(model.lastRun?.summary == "No accounts synced\n1 needs attention")
        #expect(model.resultLines.isEmpty)
        #expect(model.accountLines.first { $0.id == "savings" }?.statusText == "Needs attention")
        #expect(try financialIDs(in: bundle).isEmpty)
    }

    @Test(arguments: [false, true])
    func laterApplyFailureKeepsCommittedSummaryAndRetryIsIdempotent(cancelDuringRefresh: Bool) async throws {
        let firstRemote = oneTapRemoteAccount(id: "one-tap-1", name: "Checking")
        let secondRemote = oneTapRemoteAccount(id: "one-tap-2", name: "Savings")
        let transport = StubSimpleFINTransport(
            remoteAccounts: [firstRemote, secondRemote],
            response: SimpleFINTransactionsResponse(
                downloads: [
                    firstRemote.accountID: oneTapDownload(transactions: [
                        oneTapTransaction(
                            id: "committed-before-failure",
                            remoteAccountID: firstRemote.accountID,
                            amount: "-4.00"
                        )
                    ]),
                    secondRemote.accountID: oneTapDownload(
                        transactions: [
                            oneTapTransaction(
                                id: "rolled-back-second",
                                remoteAccountID: secondRemote.accountID,
                                amount: "-9.00"
                            )
                        ],
                        currentBalance: BankSyncDecimalBalance(amount: "50.00", currency: "USD")
                    )
                ],
                errorType: nil,
                errorCode: nil
            )
        )
        let (model, bundle) = try await makeOneTapModel(
            transport: transport,
            links: [("checking", firstRemote), ("savings", secondRemote)]
        )
        let queue = try DatabaseQueue(
            path: bundle.fileManager.databaseURL(fileID: "file-1").path
        )
        if cancelDuringRefresh {
            // The first account has committed when its payee cache reloads.
            bundle.store.seams.payeeSnapshotReadHook = { _ in withUnsafeCurrentTask { $0?.cancel() } }
        } else {
            try await queue.write { db in
                try db.execute(sql: """
                    CREATE TRIGGER reject_second_one_tap_apply
                    BEFORE UPDATE OF bank_sync_status ON accounts
                    WHEN OLD.id = 'savings'
                    BEGIN SELECT RAISE(ABORT, 'synthetic second-account failure'); END
                    """)
            }
        }

        await model.syncAll()

        if cancelDuringRefresh {
            bundle.store.seams.payeeSnapshotReadHook = nil
            #expect(model.phase == .ready && model.canSyncAll)
        } else if case .failed = model.phase {
            try await queue.write { db in
                try db.execute(sql: "DROP TRIGGER reject_second_one_tap_apply")
            }
        } else {
            Issue.record("Expected the second account apply to fail")
            return
        }
        let stopped = "Stopped after 1 of 2 accounts\n1 added"
        #expect(model.lastRun?.summary == stopped)
        #expect(try await bundle.store.bankSync.bankSyncLastRun(budgetID: "group-1")?.summary == stopped)
        #expect(model.resultLines.map(\.id) == ["checking"])
        #expect(model.resultLines.map(\.addedCount) == [1])
        #expect(model.resultLines.map(\.updatedCount) == [0])
        #expect(try financialIDs(in: bundle) == ["committed-before-failure"])
        #expect(try startingBalanceCount(in: bundle) == 0)

        await model.syncAll()

        #expect(model.phase == .ready)
        #expect(model.resultLines.map(\.id) == ["savings"])
        #expect(model.resultLines.first?.addedCount == 1 && model.resultLines.first?.openingBalanceText != nil)
        #expect(model.lastRun?.summary == "2 accounts synced\n1 added · 1 opening balance added")
        #expect(try financialIDs(in: bundle) == [
            "committed-before-failure", "rolled-back-second"
        ])
        #expect(try startingBalanceCount(in: bundle) == 1)

        await model.syncAll()

        #expect(model.phase == .ready)
        #expect(model.lastRun?.summary == "2 accounts synced\nNo changes")
        #expect(try financialIDs(in: bundle) == [
            "committed-before-failure", "rolled-back-second"
        ])
        #expect(try startingBalanceCount(in: bundle) == 1)
    }

    @Test func concurrentTapsAndLoadDuringDownloadStartOnlyOneRun() async throws {
        let remote = oneTapRemoteAccount(id: "one-tap-suspended", name: "Savings")
        let transport = SuspendedOneTapTransport(response: SimpleFINTransactionsResponse(
            downloads: [
                remote.accountID: oneTapDownload(transactions: [
                    oneTapTransaction(
                        id: "only-once",
                        remoteAccountID: remote.accountID,
                        amount: "-4.00"
                    )
                ])
            ],
            errorType: nil,
            errorCode: nil
        ))
        let (model, bundle) = try await makeOneTapModel(
            transport: transport,
            links: [("savings", remote)]
        )
        let primary = Task { @MainActor in await model.syncAll() }
        defer { transport.releaseTransactions() }
        do {
            try await transport.waitUntilTransactionRequested()
        } catch {
            primary.cancel()
            transport.releaseTransactions()
            await primary.value
            throw error
        }

        let repeatedTap = Task { @MainActor in await model.syncAll() }
        let anotherTap = Task { @MainActor in await model.syncAll() }
        let overlappingLoad = Task { @MainActor in await model.load() }
        await repeatedTap.value
        await anotherTap.value
        await overlappingLoad.value

        #expect(model.phase == .downloading)
        #expect(transport.transactionRequestCount == 1)
        transport.releaseTransactions()
        await primary.value

        #expect(model.phase == .ready)
        #expect(transport.transactionRequestCount == 1)
        #expect(try financialIDs(in: bundle) == ["only-once"])
    }

    // iOS execution time and leaving the account screen are outside the server oracle.
    @Test(arguments: [(false, true), (true, true), (false, false)])
    func accountSyncOutlivesItsMenuUntilExpiration(expires: Bool, dismiss: Bool) async throws {
        let remote = oneTapRemoteAccount(id: "delayed", name: "Savings")
        let transport = SuspendedOneTapTransport(response: SimpleFINTransactionsResponse(
            downloads: [remote.accountID: oneTapDownload(transactions: [
                oneTapTransaction(id: "late", remoteAccountID: remote.accountID, amount: "-4.00")
            ])], errorType: nil, errorCode: nil
        ))
        let (_, bundle) = try await makeOneTapModel(transport: transport, links: [("savings", remote)])
        let store = bundle.store
        let execution = FakeBackgroundExecution()
        let coordinator = AccountBankSyncCoordinator()
        let identity = AccountBankSyncCoordinator.Identity(
            budgetID: "group-1", accountID: "savings", generation: store.budgetSessionGeneration,
            server: store.openedServerURLString, linkRevision: 0
        )
        await coordinator.prepare(identity) { id in
            BankSyncViewModel(
                bankSync: store.bankSync, runs: store.bankSyncPlans, simpleFIN: store.simpleFIN,
                enableBanking: store.enableBanking, budgetID: id, currency: .usd, backgroundExecution: execution
            )
        }
        var refreshed = false
        // The menu was prepared with real values. By tap time Sample Values is on.
        let run = Task { @MainActor in
            await coordinator.sync(identity, isPrivacyModeEnabled: true) { refreshed = true }
        }
        defer { transport.releaseTransactions() }
        do {
            try await transport.waitUntilTransactionRequested()
        } catch {
            run.cancel()
            transport.releaseTransactions()
            await run.value
            throw error
        }
        #expect(execution.active == 1 && coordinator.isSyncing)
        if dismiss { coordinator.dismiss() }
        if expires { execution.expirationHandlers.first?() }
        transport.releaseTransactions()
        await run.value
        #expect(execution.begins == 1 && execution.ends == 1 && !coordinator.isSyncing)
        let sample = PrivacyDisplay.sampleName(for: .account, id: "savings")
        #expect(coordinator.message == (dismiss ? nil : "\(sample) synced\n1 added"))
        #expect(refreshed == !expires)
        #expect(try financialIDs(in: bundle) == (expires ? [] : ["late"]))
        let saved = try await store.bankSync.bankSyncLastRun(budgetID: "group-1")
        #expect(expires ? saved == nil : saved?.trigger == .account)
    }

    @Test func cancelledDownloadCannotApplyItsCancellationInsensitiveResponse() async throws {
        let remote = oneTapRemoteAccount(id: "one-tap-cancelled", name: "Savings")
        let transport = SuspendedOneTapTransport(response: SimpleFINTransactionsResponse(
            downloads: [
                remote.accountID: oneTapDownload(transactions: [
                    oneTapTransaction(
                        id: "cancelled-late-row",
                        remoteAccountID: remote.accountID,
                        amount: "-4.00"
                    )
                ])
            ],
            errorType: nil,
            errorCode: nil
        ))
        let (model, bundle) = try await makeOneTapModel(
            transport: transport,
            links: [("savings", remote)]
        )
        let cancelledRun = Task { @MainActor in await model.syncAll() }
        defer { transport.releaseTransactions() }
        do {
            try await transport.waitUntilTransactionRequested()
        } catch {
            cancelledRun.cancel()
            transport.releaseTransactions()
            await cancelledRun.value
            throw error
        }

        cancelledRun.cancel()
        transport.releaseTransactions()
        await cancelledRun.value

        #expect(model.phase == .ready)
        #expect(model.resultLines.isEmpty)
        #expect(model.lastRun?.summary == nil)
        #expect(try financialIDs(in: bundle).isEmpty)
        #expect(model.canSyncAll)

        await model.syncAll()

        #expect(model.phase == .ready)
        #expect(model.lastRun?.summary == "1 account synced\n1 added")
        #expect(transport.transactionRequestCount == 2)
        #expect(try financialIDs(in: bundle) == ["cancelled-late-row"])
    }

    @Test func replacementSessionRejectsLateDownloadWithoutPublishingItsResult() async throws {
        let remote = oneTapRemoteAccount(id: "one-tap-retired", name: "Savings")
        let transport = SuspendedOneTapTransport(response: SimpleFINTransactionsResponse(
            downloads: [
                remote.accountID: oneTapDownload(transactions: [
                    oneTapTransaction(
                        id: "retired-session-row",
                        remoteAccountID: remote.accountID,
                        amount: "-4.00"
                    )
                ])
            ],
            errorType: nil,
            errorCode: nil
        ))
        let (retiredModel, bundle) = try await makeOneTapModel(
            transport: transport,
            links: [("savings", remote)]
        )
        let retiredDatabase = try bundle.store.requireDatabase(for: "group-1")
        let retiredRun = Task { @MainActor in await retiredModel.syncAll() }
        defer { transport.releaseTransactions() }
        do {
            try await transport.waitUntilTransactionRequested()
        } catch {
            retiredRun.cancel()
            transport.releaseTransactions()
            await retiredRun.value
            throw error
        }

        bundle.store.closeOpenBudget()
        #expect(try await bundle.store.openCachedBudget(bundle.budget))
        bundle.store.openedServerURLString = "https://sync.example"
        let replacement = BankSyncLastRun(finishedAt: Date(), trigger: .manual, summary: "Replacement run")
        try await bundle.store.bankSync.recordBankSyncLastRun(replacement, budgetID: "group-1")
        let replacementModel = BankSyncViewModel(
            store: bundle.store,
            budgetID: "group-1",
            currency: .usd
        )
        await replacementModel.load()
        #expect(replacementModel.phase == .ready)
        #expect(replacementModel.canSyncAll)

        transport.releaseTransactions()
        await retiredRun.value

        #expect(retiredModel.phase == .downloading)
        #expect(retiredModel.resultLines.isEmpty)
        #expect(retiredModel.lastRun?.summary == nil)
        #expect(try financialIDs(in: bundle).isEmpty)
        let bank = bundle.store.bankSync
        #expect(try await bank.bankSyncLastRun(budgetID: "group-1")?.summary == replacement.summary)

        // Background work can still hold the old database for this same file.
        let late = BankSyncLastRun(finishedAt: Date(), trigger: .background, summary: "Retired run")
        await #expect(throws: CancellationError.self) {
            try await BankSyncRunSQL.saveBankSyncLastRun(late, in: retiredDatabase)
        }
        await #expect(throws: CancellationError.self) {
            try await BankSyncRunSQL.saveSimpleFINBackgroundAttempt(late.finishedAt, in: retiredDatabase)
        }
        let current = try bundle.store.requireDatabase(for: "group-1")
        #expect(try await BankSyncRunSQL.simpleFINBackgroundAttempt(in: current) == nil)
        #expect(try await bank.bankSyncLastRun(budgetID: "group-1")?.summary == replacement.summary)

        await replacementModel.syncAll()

        #expect(replacementModel.phase == .ready)
        #expect(replacementModel.lastRun?.summary == "1 account synced\n1 added")
        #expect(transport.transactionRequestCount == 2)
        #expect(try financialIDs(in: bundle) == ["retired-session-row"])
    }

    @Test func oneTapLastRunPersistsForTheNextScreenVisit() async throws {
        let remote = oneTapRemoteAccount(id: "one-tap-persisted", name: "Savings")
        let transport = StubSimpleFINTransport(response: SimpleFINTransactionsResponse(
            downloads: [
                remote.accountID: oneTapDownload(transactions: [
                    oneTapTransaction(id: "persisted-row", remoteAccountID: remote.accountID, amount: "-4.00")
                ])
            ],
            errorType: nil,
            errorCode: nil
        ))
        // Installed builds have no tally column and only update the original columns on conflict.
        let legacy = "Savings · SimpleFIN · Added 1 transaction"
        let (model, bundle) = try await makeOneTapModel(
            transport: transport,
            links: [("savings", remote)],
            additionalFixtureSQL: """
                CREATE TABLE actualist_bank_sync_last_run (
                    id INTEGER PRIMARY KEY, finished_at REAL, trigger TEXT, summary TEXT, failure TEXT
                );
                INSERT INTO actualist_bank_sync_last_run VALUES (1, 1, 'account', 'Savings · SimpleFIN · Added 1 transaction', NULL);
                """
        )
        #expect(model.lastRunSummary?.text == legacy)
        model.updatePrivacyMode(true)
        #expect(model.lastRunSummary == nil)

        await model.syncAll()
        #expect(model.lastRun?.summary == "1 account synced\n1 added")

        let revisit = BankSyncViewModel(store: bundle.store, budgetID: "group-1", currency: .usd)
        await revisit.load()
        let saved = try #require(model.lastRun)
        let restored = try #require(revisit.lastRun)
        #expect(restored.summary == saved.summary)
        #expect(restored.tally != nil && restored.tally == saved.tally)
        #expect(restored.trigger == .manual)
        // SQLite REAL keeps the time to well under a millisecond, not bit-exact.
        #expect(abs(restored.finishedAt.timeIntervalSince(saved.finishedAt)) < 0.001)
        #expect(revisit.lastRunCaption == "Sync All · just now")
        let database = try bundle.store.requireDatabase(for: "group-1")
        try await database.queue.write { db in
            try db.execute(sql: """
                UPDATE actualist_bank_sync_last_run SET finished_at = 2, trigger = 'account', summary = ?, failure = NULL
                """, arguments: [legacy])
        }
        await revisit.load()
        #expect(revisit.lastRun?.tally == nil && revisit.lastRunSummary?.text == legacy)
    }

    private func makeOneTapModel(
        transport: any SimpleFINServerTransport,
        links: [(localAccountID: String, remote: SimpleFINRemoteAccount)],
        additionalFixtureSQL: String = ""
    ) async throws -> (BankSyncViewModel, OpenedWritableStoreBundle) {
        let bundle = try await makeOpenedWritableStoreBundle(
            syncTransportFactory: { _ in RecordingSyncTransport() },
            simpleFINTransportFactory: { _ in transport },
            pendingLocalMessageFlushRetryDelays: [],
            additionalFixtureSQL: Self.bankSyncColumnsSQL + """
                CREATE TABLE IF NOT EXISTS preferences (id TEXT PRIMARY KEY, value TEXT);
                INSERT OR REPLACE INTO preferences VALUES ('defaultCurrencyCode', 'USD');
                """ + additionalFixtureSQL
        )
        bundle.store.openedServerURLString = "https://sync.example"
        try bundle.keychain.saveActualSyncToken("one-tap-sync-token")
        for link in links {
            try await bundle.store.bankSync.linkBankAccount(
                link.localAccountID,
                to: link.remote,
                budgetID: "group-1"
            )
        }
        let model = BankSyncViewModel(
            store: bundle.store,
            budgetID: "group-1",
            currency: .usd
        )
        await model.load()
        #expect(model.phase == .ready)
        #expect(model.canSyncAll)
        return (model, bundle)
    }

    private func oneTapRemoteAccount(
        id: String,
        name: String
    ) -> SimpleFINRemoteAccount {
        SimpleFINRemoteAccount(
            accountID: id,
            name: name,
            balance: nil,
            currency: "USD",
            institution: nil,
            orgName: "Synthetic Bank",
            orgDomain: "synthetic.example",
            orgID: nil
        )
    }

    private func oneTapTransaction(
        id: String,
        remoteAccountID: String,
        amount: String?,
        currency: String? = "USD"
    ) -> BankSyncRemoteTransaction {
        BankSyncRemoteTransaction(
            id: id,
            dateUnixSeconds: 1_782_993_600,
            amount: amount,
            currency: currency,
            payeeName: "One Tap Payee",
            notes: nil,
            booked: true,
            accountID: remoteAccountID
        )
    }

    private func oneTapDownload(
        transactions: [BankSyncRemoteTransaction],
        currentBalance: BankSyncDecimalBalance? = nil,
        errorCode: String? = nil
    ) -> BankSyncAccountDownload {
        BankSyncAccountDownload(
            transactions: transactions,
            currentBalance: currentBalance,
            startingBalance: nil,
            errorType: errorCode,
            errorCode: errorCode
        )
    }

    private func financialIDs(in bundle: OpenedWritableStoreBundle) throws -> [String] {
        try storedCRDTMessages(at: bundle.fileManager.databaseURL(fileID: "file-1"))
            .filter { $0.dataset == "transactions" && $0.column == "financial_id" }
            .map { String($0.serializedValue.dropFirst(2)) }
            .sorted()
    }

    private func startingBalanceCount(in bundle: OpenedWritableStoreBundle) throws -> Int {
        try storedCRDTMessages(at: bundle.fileManager.databaseURL(fileID: "file-1"))
            .filter { message in
                message.dataset == "transactions"
                    && message.column == "starting_balance_flag"
                    && message.serializedValue == "N:1"
            }
            .count
    }
}

private final class SuspendedOneTapTransport: SimpleFINServerTransport, Sendable {
    private struct State: Sendable {
        var transactionRequestCount = 0
    }

    private let response: SimpleFINTransactionsResponse
    private let state = Mutex(State())
    private let transactionRequested = TestLatch()
    private let transactionsReleased = TestLatch()

    init(response: SimpleFINTransactionsResponse) {
        self.response = response
    }

    var transactionRequestCount: Int {
        state.withLock { $0.transactionRequestCount }
    }

    func simpleFINStatus(fileID: String, token: String) async throws -> BankSyncServerSupport {
        .configured
    }

    func simpleFINAccounts(fileID: String, token: String) async throws -> [SimpleFINRemoteAccount]? {
        []
    }

    func simpleFINTransactions(
        fileID: String,
        token: String,
        accountIDs: [String],
        startDates: [String]
    ) async throws -> SimpleFINTransactionsResponse? {
        state.withLock { $0.transactionRequestCount += 1 }
        transactionRequested.trip()
        // Intentionally ignores task cancellation until the test releases the
        // provider, matching a late network callback that still returns data.
        await transactionsReleased.wait()
        return response
    }

    func waitUntilTransactionRequested() async throws {
        try await waitForOneTapLatch(
            transactionRequested,
            description: "SimpleFIN transaction request"
        )
    }

    func releaseTransactions() {
        transactionsReleased.trip()
    }
}

private struct OneTapLatchTimeout: LocalizedError {
    let description: String

    var errorDescription: String? {
        "Timed out waiting for \(description)."
    }
}

private func waitForOneTapLatch(
    _ latch: TestLatch,
    description: String
) async throws {
    let reached = try await withThrowingTaskGroup(of: Bool.self) { group in
        group.addTask {
            try await withTaskCancellationHandler {
                await latch.wait()
                try Task.checkCancellation()
                return true
            } onCancel: {
                latch.trip()
            }
        }
        group.addTask {
            try await Task.sleep(for: .seconds(10))
            return false
        }
        defer { group.cancelAll() }
        let first = try await group.next() ?? false
        if !first {
            // Release the cancellation-insensitive latch waiter before leaving
            // the task group; the caller releases and awaits the operation.
            latch.trip()
        }
        group.cancelAll()
        return first
    }
    guard reached else {
        throw OneTapLatchTimeout(description: description)
    }
}
