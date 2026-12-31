import Foundation
import Testing
@testable import Actualist

/// A sync reset gives the server's file a new group ID while the copy on this
/// device keeps the old one. The budget stays usable here, and Reimport moves
/// it to the new ID.
@MainActor
struct SyncResetRecoveryTests {
    private let support = LocalFirstActualStoreTests()

    private nonisolated static func serverFile(groupID: String?, keyID: String? = nil) -> ActualSyncRemoteFile {
        ActualSyncRemoteFile(
            fileID: "file-1", groupID: groupID, name: "Renamed Budget",
            encryptKeyID: keyID, requiresEncryptionPassword: keyID != nil
        )
    }

    /// The open budget `group-1`, the app state of a session showing it, and
    /// the server's sync, which refuses with `refusal` until it is changed.
    private func makeSession(
        refusal: ActualSyncRejectionReason?,
        server: any ActualServerConnectionTransport
    ) async throws -> (bundle: LocalFirstActualStoreTests.OpenedWritableStoreBundle, state: AppState, sync: RefusingSyncTransport) {
        let sync = RefusingSyncTransport(refusal: refusal)
        let bundle = try await support.makeOpenedWritableStoreBundle(
            syncTransportFactory: { _ in sync },
            connectionTransportFactory: { _ in server }
        )
        try bundle.keychain.saveActualSyncToken("token")
        let state = try support.makeAppState(for: bundle)
        await state.beginForegroundSession()
        #expect(state.isReadyForMainTabs)
        return (bundle, state, sync)
    }

    @Test(arguments: [
        (ActualSyncRejectionReason.fileHasReset, serverFile(groupID: "group-2"), BudgetSyncBlock.reset),
        (.fileHasNewKey, serverFile(groupID: "group-2", keyID: "new-key"), .reset),
        (.fileNeedsUpload, serverFile(groupID: nil), .needsUpload)
    ])
    func downloadedBudgetOpensWhileItsSyncIsBlocked(
        reason: ActualSyncRejectionReason, file: ActualSyncRemoteFile, block: BudgetSyncBlock
    ) async throws {
        let (bundle, state, _) = try await makeSession(
            refusal: reason, server: ConfigurableConnectionTransport(files: [file])
        )
        bundle.store.closeOpenBudget()
        try await state.loadBudgets()
        let listed = try #require(state.budgets.first)

        // The first selection opens the copy without the server; the sync after
        // its presentation finds the block. The second finds the budget open and
        // only refreshes it. Each one makes the alert due for a reset, never for
        // a pending upload.
        let alert: SyncResetCoordinator.State = block == .reset ? .due(budgetID: "group-1") : .idle
        for selection in 0..<2 {
            #expect(await state.selectBudgetForCurrentBackend(listed) == .opened)
            if selection == 0 {
                #expect(state.connectionStatus == .connecting)
                #expect(state.syncReset.state == .idle)
                await state.budgetDidPresent("group-1")?.value
            }
            #expect(state.connectionStatus == .syncBlocked)
            #expect(state.syncReset.state == alert)
            state.syncReset.dismiss(alert)
        }

        #expect(bundle.store.syncStatus(budgetID: "group-1")?.syncBlock == block)
        #expect(state.settings.selectedBudgetID == "group-1")
        #expect(state.isReadyForMainTabs)
    }

    @Test func openBudgetSurvivesAListThatNoLongerHasItsID() async throws {
        let (_, state, _) = try await makeSession(
            refusal: .fileHasReset,
            server: ConfigurableConnectionTransport(files: [Self.serverFile(groupID: "group-2")])
        )
        await state.refreshLocalFirstData(budgetID: "group-1")

        try await state.loadBudgets()

        #expect(state.budgets.map(\.syncID) == ["group-2"])
        #expect(state.selectedBudget?.syncID == "group-1")
        #expect(state.connectionStatus == .syncBlocked)
        #expect(state.isReadyForMainTabs)
    }

    @Test func signingInAgainKeepsAResetBudgetOpen() async throws {
        let (bundle, state, _) = try await makeSession(
            refusal: .fileHasReset,
            server: ConfigurableConnectionTransport(files: [Self.serverFile(groupID: "group-2")], token: "renewed")
        )
        await state.refreshLocalFirstData(budgetID: "group-1")

        #expect(await state.saveLocalFirstConnection(serverURLString: "https://sync.example", password: "password"))

        #expect(try bundle.keychain.readActualSyncToken() == "renewed")
        #expect(state.settings.selectedBudgetID == "group-1")
        #expect(state.selectedBudget?.syncID == "group-1")
        #expect(state.connectionStatus == .syncBlocked)
        #expect(state.isReadyForMainTabs)
    }

    /// The status turns from online to blocked with the first refused edit
    /// sync and stays blocked; only a reset raises the alert.
    @Test(arguments: [ActualSyncRejectionReason.fileHasReset, .fileNeedsUpload])
    func anEditsSyncRaisesTheAlertOnceAndARefreshRaisesItAgain(reason: ActualSyncRejectionReason) async throws {
        let (bundle, state, sync) = try await makeSession(
            refusal: nil, server: ConfigurableConnectionTransport(files: [Self.serverFile(groupID: "group-2")])
        )
        bundle.store.openedServerURLString = "https://sync.example"
        await state.refreshLocalFirstData(budgetID: "group-1")
        #expect(state.connectionStatus == .online)
        await sync.refuse(with: reason)
        let due = SyncResetCoordinator.State.due(budgetID: "group-1")
        let alert: SyncResetCoordinator.State = reason == .fileHasReset ? due : .idle
        func editAndSync(budgeted: Int, budgetID: String = "group-1") async throws {
            _ = try await bundle.store.budget.assignCategoryBudgetAndRefresh(
                expectedMode: nil, categoryID: "groceries", budgeted: budgeted,
                budgetID: budgetID, month: "2026-07"
            ) {}
            await bundle.store.retryPendingLocalMessageFlush()
        }

        try await editAndSync(budgeted: 62_500)
        #expect(bundle.store.syncStatus?.syncBlock == BudgetSyncBlock(ActualAPIError.syncRejected(status: 400, reason: reason)))
        #expect(await ObservedTestState { state.connectionStatus == .syncBlocked }.holds())
        #expect(state.syncReset.state == alert)

        // Continue: the next edit's sync finds the same block and stays quiet.
        state.syncReset.dismiss(alert)
        try await editAndSync(budgeted: 70_000)
        #expect(state.syncReset.state == .idle)
        #expect(state.connectionStatus == .syncBlocked)

        await state.refreshLocalFirstData(budgetID: "group-1")
        #expect(state.syncReset.state == alert)

        // Switching to another blocked budget while the alert still waits
        // (a sheet is up): it goes, and the new budget's shows once.
        let other = try support.installCachedBudget(in: bundle, fileID: "file-2", groupID: "group-2")
        #expect(await state.selectBudgetForCurrentBackend(other) == .opened)
        // The switch opens the copy without the server; the sync after its presentation finds the block.
        await state.budgetDidPresent("group-2")?.value
        if reason == .fileHasReset { await ObservedTestState { state.syncReset.state != due }.wait() }
        let switched: SyncResetCoordinator.State = reason == .fileHasReset ? .due(budgetID: "group-2") : .idle
        #expect(state.syncReset.state == switched)
        // The old alert's buttons were built for group-1 and do nothing now.
        state.syncReset.dismiss(due)
        #expect(await !state.syncReset.download(budgetID: "group-1", appState: state))
        #expect(state.syncReset.state == switched)
        state.syncReset.dismiss(switched)
        try await editAndSync(budgeted: 80_000, budgetID: "group-2")
        #expect(state.syncReset.state == .idle)

        // A sync the server accepts again clears the block and the status.
        await sync.refuse(with: nil)
        await state.refreshLocalFirstData(budgetID: "group-2")
        #expect(state.connectionStatus == .online)
        #expect(bundle.store.syncStatus?.syncBlock == nil)
    }

    /// Download Again from a reset copy. Signing in to the same server during
    /// the download, or after its file swap, renews the credentials only: the
    /// reimport still owns the session and selects the budget under its new ID.
    enum SignIn: CaseIterable { case none, beforeSwap, afterSwap }

    @Test(arguments: SignIn.allCases)
    func reimportUnderANewIDKeepsTheBudgetSelected(signIn: SignIn) async throws {
        let gate = StubConnectionWaitGate()
        let archive = try support.makeArchiveData(databaseURL: support.makeSQLiteFixture())
        let (bundle, state, sync) = try await makeSession(refusal: .fileHasReset, server: StubConnectionTransport(
            files: [Self.serverFile(groupID: "group-2")], downloadData: archive, downloadGate: gate
        ))
        await state.refreshLocalFirstData(budgetID: "group-1")
        #expect(state.connectionStatus == .syncBlocked)
        await sync.refuse(with: nil)
        state.settings.setBackgroundPreferences(
            .init(transactionAlertsEnabled: true, bankSyncEnabled: true), budgetID: "group-1"
        )
        state.setDefaultAccountID("checking", budgetID: "group-1")
        var shellStayedUp = false
        bundle.store.seams.budgetOpenSuspension = {
            shellStayedUp = state.isReadyForMainTabs
            if signIn == .afterSwap {
                #expect(await state.saveLocalFirstConnection(serverURLString: "https://sync.example", password: "password"))
            }
        }

        let download = Task { await state.syncReset.download(budgetID: "group-1", appState: state) }
        await gate.waitForEntry()
        if signIn == .beforeSwap {
            #expect(await state.saveLocalFirstConnection(serverURLString: "https://sync.example", password: "password"))
        }
        await gate.release()

        #expect(await download.value)
        #expect(state.syncReset.state == .idle)
        #expect(shellStayedUp)
        #expect(state.isReadyForMainTabs)
        #expect(state.connectionStatus == .online)
        #expect(bundle.store.syncStatus?.syncBlock == nil)
        #expect(bundle.store.isOpen(budgetID: "group-2"))
        #expect(state.selectedBudget?.syncID == "group-2")
        #expect(state.budgets.map(\.syncID) == ["group-2"])
        let saved = state.settingsStore.load()
        #expect(saved.selectedBudgetID == "group-2")
        #expect(saved.selectedBudgetName == "Renamed Budget")
        #expect(saved.defaultAccountIDByBudgetID == ["group-2": "checking"])
        #expect(saved.backgroundTransactionRefreshEnabled)
        #expect(saved.simplefinBackgroundSyncEnabled)
        #expect(saved.backgroundPreferencesByBudgetID.keys.sorted() == ["group-2"])
    }

    /// A download that keeps the old copy, refused by the server: a failure
    /// after the file swap (the reset's upload is still pending), the user's
    /// Cancel after it, or a wrong encryption password before it. Cancel keeps
    /// the transition, the shell and the download cover until the old copy is
    /// open again. The copy keeps its block, so signing in again afterwards
    /// stays blocked. A sign-in to the same server during the download renews
    /// the credentials and changes none of these endings.
    enum Ending: CaseIterable { case failed, cancelled, wrongPassword }

    @Test(arguments: Ending.allCases, [false, true])
    func unfinishedReimportRestoresTheOldCopyAndStatus(ending: Ending, signsIn: Bool) async throws {
        let archive = try support.makeArchiveData(databaseURL: support.makeSQLiteFixture(
            extraSQL: "INSERT INTO accounts VALUES ('replacement', 'Replacement', 0, 0, 0, 2)"
        ))
        let gate = StubConnectionWaitGate()
        let encrypted = ending == .wrongPassword
        let refusal: ActualSyncRejectionReason = ending == .failed ? .fileNeedsUpload : .fileHasReset
        let (bundle, state, _) = try await makeSession(
            refusal: refusal,
            server: StubConnectionTransport(
                files: [Self.serverFile(groupID: "group-2", keyID: encrypted ? "new-key" : nil)],
                downloadData: archive,
                downloadGate: encrypted ? nil : gate,
                userKeyGate: encrypted ? gate : nil,
                userKeyResponse: try makeUserKeyResponse(password: "current", keyID: "new-key", salt: "server-salt")
            )
        )
        await state.refreshLocalFirstData(budgetID: "group-1")
        #expect(state.connectionStatus == .syncBlocked)
        var openCount = 0
        var heldThroughRollback = false
        bundle.store.seams.budgetOpenSuspension = {
            openCount += 1
            guard case .downloading(let download) = state.syncReset.state else { return }
            if openCount == 1, ending == .cancelled {
                state.syncReset.cancel(download, transitions: state.budgetSessionTransitions)
            } else if openCount == 2 {
                heldThroughRollback = state.isReadyForMainTabs && state.budgetSessionTransitions.isTransitionInFlight
            }
        }

        let download = Task {
            await state.syncReset.download(
                budgetID: "group-1", encryptionPassword: encrypted ? "wrong" : nil, appState: state
            )
        }
        await gate.waitForEntry()
        if signsIn {
            #expect(await state.saveLocalFirstConnection(serverURLString: "https://sync.example", password: "password"))
        }
        await gate.release()
        #expect(await !download.value)

        #expect(openCount == (encrypted ? 0 : 2))
        #expect(heldThroughRollback != encrypted)
        switch ending {
        case .cancelled:
            #expect(state.syncReset.state == .idle)
        case .wrongPassword:
            #expect(state.syncReset.state == .needsPassword(
                budgetID: "group-1", error: LocalFirstError.invalidEncryptionPassword.userFacingMessage
            ))
        case .failed:
            guard case .failed("group-1", let message) = state.syncReset.state else {
                Issue.record("Expected the failure alert, got \(state.syncReset.state)")
                return
            }
            #expect(message.hasSuffix("Your copy on this device has not changed."))
        }
        #expect(try bundle.keychain.readActualSyncToken() == (signsIn ? "staged-token" : "token"))
        #expect(state.connectionStatus == .syncBlocked)
        #expect(bundle.store.syncStatus?.syncBlock == BudgetSyncBlock(ActualAPIError.syncRejected(status: 400, reason: refusal)))
        let ended = state.syncReset.state
        #expect(await state.saveLocalFirstConnection(serverURLString: "https://sync.example", password: "password"))
        #expect(state.connectionStatus == .syncBlocked)
        #expect(state.syncReset.state == ended)
        #expect(state.settings.selectedBudgetID == "group-1")
        #expect(state.isReadyForMainTabs)
        #expect(bundle.store.isOpen(budgetID: "group-1"))
        // Only a reopened copy has reloaded its account list.
        let accounts = bundle.store.accounts.accountDisplays(budgetID: "group-1").map(\.account.id)
        #expect(accounts.contains("checking") != encrypted)
        #expect(!accounts.contains("replacement"))
    }

    @Test(arguments: [("file-1", "group-2", true), ("file-1", "group-1", false), ("file-2", "group-2", false)])
    func selectingABudgetMovesPerBudgetSettingsOnlyForTheSameFile(
        fileID: String, groupID: String, moves: Bool
    ) {
        let reportDefaults = ReportExplorerFilters.defaults(for: .cashFlow)
        let remembered = RememberedReportFilters(reportDefaults, defaults: reportDefaults)
        func makeSettings(selected: ActualBudget, entriesUnder id: String, backgroundOn: Bool = true) -> AppSettings {
            AppSettings(
                selectedBudgetID: selected.syncID,
                selectedBudgetName: selected.name,
                selectedLocalFirstFileID: selected.localFirstFileID,
                selectedLocalFirstGroupID: selected.groupId,
                accountOrderByBudgetID: [id: ["savings", "checking"], "other": ["cash"]],
                defaultAccountIDByBudgetID: [id: "checking", "other": "cash"],
                walletAccountLinksByBudgetID: [id: ["card": "checking"], "other": ["card": "cash"]],
                categoryGroupExpansionByBudgetID: [id: BudgetGroupExpansion(choices: ["bills": false])],
                defaultSpendingFilterIDByBudgetID: [id: "filter", "other": "other-filter"],
                rememberedReportFiltersByBudgetID: [id: ["cashFlow": remembered], "other": ["netWorth": remembered]],
                backgroundTransactionRefreshEnabled: backgroundOn,
                simplefinBackgroundSyncEnabled: backgroundOn,
                backgroundPreferencesByBudgetID: [
                    id: .init(transactionAlertsEnabled: true, bankSyncEnabled: true), "other": .init(bankSyncEnabled: true)
                ],
                pendingNewTransactionIDsByAccount: ["\(id)|checking": ["txn"], "\(id)-b|checking": ["other-txn"]]
            )
        }
        func makeBudget(_ fileID: String, _ groupID: String) -> ActualBudget {
            ActualBudget(budgetID: fileID, cloudFileId: fileID, groupId: groupID, name: groupID, state: nil)
        }
        let target = makeBudget(fileID, groupID)
        var settings = makeSettings(selected: makeBudget("file-1", "group-1"), entriesUnder: "group-1")

        settings.selectBudget(target)

        // Another budget brings its own background settings: none, so off.
        var expected = makeSettings(
            selected: target, entriesUnder: moves ? "group-2" : "group-1", backgroundOn: moves || groupID == "group-1"
        )
        // A different budget whose ID starts with the moved one keeps its entry.
        expected.pendingNewTransactionIDsByAccount = [
            "\(moves ? "group-2" : "group-1")|checking": ["txn"], "group-1-b|checking": ["other-txn"]
        ]
        #expect(settings == expected)
    }
}

/// A sync server that refuses this copy with `refusal` while it is set, and
/// otherwise syncs like `RecordingSyncTransport`.
actor RefusingSyncTransport: ActualSyncTransport {
    private var refusal: ActualSyncRejectionReason?
    private let accepted = RecordingSyncTransport()

    init(refusal: ActualSyncRejectionReason?) {
        self.refusal = refusal
    }

    func refuse(with refusal: ActualSyncRejectionReason?) {
        self.refusal = refusal
    }

    func sync(data: Data, token: String) async throws -> Data {
        if let refusal { throw ActualAPIError.syncRejected(status: 400, reason: refusal) }
        return try await accepted.sync(data: data, token: token)
    }
}
