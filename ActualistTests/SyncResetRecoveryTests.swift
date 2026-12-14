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

    /// The open budget `group-1`, and the app state of a session showing it.
    private func makeSession(
        syncError: ActualAPIError?,
        server: any ActualServerConnectionTransport
    ) async throws -> (bundle: LocalFirstActualStoreTests.OpenedWritableStoreBundle, state: AppState) {
        let bundle = try await support.makeOpenedWritableStoreBundle(
            syncTransportFactory: { _ in
                if let syncError { ErroringSyncTransport(error: syncError) } else { RecordingSyncTransport() }
            },
            connectionTransportFactory: { _ in server }
        )
        try bundle.keychain.saveActualSyncToken("token")
        let state = try support.makeAppState(for: bundle)
        await state.beginForegroundSession()
        #expect(state.isReadyForMainTabs)
        return (bundle, state)
    }

    @Test(arguments: [
        (ActualSyncRejectionReason.fileHasReset, serverFile(groupID: "group-2"), BudgetSyncBlock.reset),
        (.fileHasNewKey, serverFile(groupID: "group-2", keyID: "new-key"), .reset),
        (.fileNeedsUpload, serverFile(groupID: nil), .needsUpload)
    ])
    func downloadedBudgetOpensWhileItsSyncIsBlocked(
        reason: ActualSyncRejectionReason, file: ActualSyncRemoteFile, block: BudgetSyncBlock
    ) async throws {
        let (bundle, state) = try await makeSession(
            syncError: .syncRejected(status: 400, reason: reason),
            server: ConfigurableConnectionTransport(files: [file])
        )
        bundle.store.closeOpenBudget()
        try await state.loadBudgets()
        let listed = try #require(state.budgets.first)

        // The second selection finds the budget open and only refreshes it.
        for _ in 0..<2 {
            #expect(await state.selectBudgetForCurrentBackend(listed) == .opened)
            #expect(state.connectionStatus == .syncBlocked)
        }

        #expect(bundle.store.syncStatus(budgetID: "group-1")?.syncBlock == block)
        #expect(state.settings.selectedBudgetID == "group-1")
        #expect(state.isReadyForMainTabs)
    }

    @Test func openBudgetSurvivesAListThatNoLongerHasItsID() async throws {
        let (_, state) = try await makeSession(
            syncError: .syncRejected(status: 400, reason: .fileHasReset),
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
        let (bundle, state) = try await makeSession(
            syncError: .syncRejected(status: 400, reason: .fileHasReset),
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

    /// Signing in during the download starts a new app session, but the
    /// finished reimport still owns the selected budget.
    @Test(arguments: [false, true])
    func reimportUnderANewIDKeepsTheBudgetSelected(signsInDuringDownload: Bool) async throws {
        let gate = StubConnectionWaitGate()
        let archive = try support.makeArchiveData(databaseURL: support.makeSQLiteFixture())
        let (bundle, state) = try await makeSession(syncError: nil, server: StubConnectionTransport(
            files: [Self.serverFile(groupID: "group-2")], downloadData: archive, downloadGate: gate
        ))
        state.settings.backgroundTransactionRefreshEnabled = true
        state.settings.simplefinBackgroundSyncEnabled = true
        state.setDefaultAccountID("checking", budgetID: "group-1")
        var shellStayedUp = false
        bundle.store.seams.budgetOpenSuspension = { shellStayedUp = state.isReadyForMainTabs }

        let reimport = Task { await state.reimportLocalFirstBudget() }
        await gate.waitForEntry()
        if signsInDuringDownload {
            #expect(await state.saveLocalFirstConnection(serverURLString: "https://sync.example", password: "password"))
        }
        await gate.release()

        #expect(await reimport.value == .opened)
        #expect(shellStayedUp)
        #expect(state.isReadyForMainTabs)
        #expect(state.connectionStatus == .online)
        #expect(bundle.store.isOpen(budgetID: "group-2"))
        #expect(state.selectedBudget?.syncID == "group-2")
        #expect(state.budgets.map(\.syncID) == ["group-2"])
        let saved = state.settingsStore.load()
        #expect(saved.selectedBudgetID == "group-2")
        #expect(saved.selectedBudgetName == "Renamed Budget")
        #expect(saved.defaultAccountIDByBudgetID == ["group-2": "checking"])
        #expect(saved.backgroundTransactionRefreshEnabled)
        #expect(saved.simplefinBackgroundSyncEnabled)
    }

    @Test(arguments: [false, true])
    func unfinishedReimportAfterTheSwapRestoresTheOldCopyAndStatus(isCancelled: Bool) async throws {
        let archive = try support.makeArchiveData(databaseURL: support.makeSQLiteFixture(
            extraSQL: "INSERT INTO accounts VALUES ('replacement', 'Replacement', 0, 0, 0, 2)"
        ))
        let (bundle, state) = try await makeSession(
            syncError: .transport(.notConnectedToInternet),
            server: StubConnectionTransport(files: [Self.serverFile(groupID: "group-2")], downloadData: archive)
        )
        state.connectionStatus = .syncBlocked
        var openCount = 0
        bundle.store.seams.budgetOpenSuspension = {
            openCount += 1
            if openCount == 1, isCancelled { state.budgetSessionTransitions.cancel() }
        }

        let outcome = await state.reimportLocalFirstBudget()

        #expect(isCancelled == (outcome == .superseded))
        #expect(openCount == 2)
        #expect(state.connectionStatus == .syncBlocked)
        #expect(state.settings.selectedBudgetID == "group-1")
        #expect(state.isReadyForMainTabs)
        let accounts = bundle.store.accounts.accountDisplays(budgetID: "group-1").map(\.account.id)
        #expect(accounts.contains("checking"))
        #expect(!accounts.contains("replacement"))
    }

    @Test(arguments: [("file-1", "group-2", true), ("file-1", "group-1", false), ("file-2", "group-2", false)])
    func selectingABudgetMovesPerBudgetSettingsOnlyForTheSameFile(
        fileID: String, groupID: String, moves: Bool
    ) {
        func makeSettings(selected: ActualBudget, entriesUnder id: String) -> AppSettings {
            AppSettings(
                selectedBudgetID: selected.syncID,
                selectedBudgetName: selected.name,
                selectedLocalFirstFileID: selected.localFirstFileID,
                selectedLocalFirstGroupID: selected.groupId,
                accountOrderByBudgetID: [id: ["savings", "checking"], "other": ["cash"]],
                defaultAccountIDByBudgetID: [id: "checking", "other": "cash"],
                walletAccountLinksByBudgetID: [id: ["card": "checking"], "other": ["card": "cash"]],
                categoryGroupExpansionByBudgetID: [id: BudgetGroupExpansion(choices: ["bills": false])],
                backgroundTransactionRefreshEnabled: true,
                simplefinBackgroundSyncEnabled: true,
                pendingNewTransactionIDsByAccount: ["\(id)|checking": ["txn"], "\(id)-b|checking": ["other-txn"]]
            )
        }
        func makeBudget(_ fileID: String, _ groupID: String) -> ActualBudget {
            ActualBudget(budgetID: fileID, cloudFileId: fileID, groupId: groupID, name: groupID, state: nil)
        }
        let target = makeBudget(fileID, groupID)
        var settings = makeSettings(selected: makeBudget("file-1", "group-1"), entriesUnder: "group-1")

        settings.selectBudget(target)

        var expected = makeSettings(selected: target, entriesUnder: moves ? "group-2" : "group-1")
        // A different budget whose ID starts with the moved one keeps its entry.
        expected.pendingNewTransactionIDsByAccount = [
            "\(moves ? "group-2" : "group-1")|checking": ["txn"], "group-1-b|checking": ["other-txn"]
        ]
        #expect(settings == expected)
    }
}
