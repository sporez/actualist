import Foundation
import Testing
@testable import Actualist

/// Switching to a budget already on this device needs no server, and the
/// server's budget list is kept for the next launch.
extension LocalFirstActualStoreTests {
    /// A downloaded budget opens offline, plain or encrypted with its saved
    /// key. The sync after its presentation fails and leaves it open.
    @Test(arguments: [false, true])
    func aDownloadedBudgetOpensOfflineAndStaysOpenWhenItsSyncFails(encrypted: Bool) async throws {
        let server = ConfigurableConnectionTransport(error: .transport(.notConnectedToInternet))
        let bundle = try await makeOpenedWritableStoreBundle(
            syncTransportFactory: { _ in RecordingSyncTransport(shouldFail: true) },
            connectionTransportFactory: { _ in server }
        )
        try bundle.keychain.saveActualSyncToken("token")
        let state = try makeAppState(for: bundle)
        await state.beginForegroundSession()
        let target = try installCachedBudget(in: bundle, fileID: "file-2", groupID: "group-2")
        if encrypted {
            let metadataURL = try bundle.fileManager.metadataURL(fileID: "file-2")
            let plain = try JSONDecoder.actual.decode(LocalFirstBudgetMetadata.self, from: Data(contentsOf: metadataURL))
            try JSONEncoder.actual.encode(LocalFirstBudgetMetadata(
                localBudgetID: plain.localBudgetID, cloudFileID: plain.cloudFileID, groupID: plain.groupID,
                budgetName: plain.budgetName, encryptionKeyID: "key-2", nodeID: plain.nodeID
            )).write(to: metadataURL)
            try bundle.keychain.saveLocalFirstEncryptionKey(Data(repeating: 7, count: 32), fileID: "file-2", keyID: "key-2")
        }

        #expect(await state.selectBudgetForCurrentBackend(target) == .opened)
        #expect(state.connectionStatus == .connecting)
        #expect(bundle.store.isOpenBudgetEncrypted == encrypted)
        #expect(state.settingsStore.load().selectedBudgetID == "group-2")

        await state.budgetDidPresent("group-2")?.value
        #expect(state.connectionStatus == .offline)
        #expect(bundle.store.isOpen(budgetID: "group-2"))
        #expect(state.isReadyForMainTabs)
        // Neither the open nor the list refresh, which waits for a server that answers.
        #expect(await server.recordedMethods().isEmpty)
    }

    enum SavedListEnding: CaseIterable { case loads, eraseAndReconnect, serverChange }

    /// The last list survives a launch, so every budget is offered before any
    /// list loads. The foreground refresh replaces it. One still loading when
    /// the connection ends saves nothing, even after a reconnect to the same
    /// server with the same budget IDs.
    @Test(arguments: SavedListEnding.allCases)
    func theSavedBudgetListSurvivesALaunchAndOnlyItsConnectionReplacesIt(_ ending: SavedListEnding) async throws {
        func budget(_ number: Int) -> ActualBudget {
            ActualSyncRemoteFile(fileID: "file-\(number)", groupID: "group-\(number)", name: "Budget \(number)").actualBudget
        }
        func server(_ numbers: [Int], gate: StubConnectionWaitGate? = nil) -> StubConnectionTransport {
            StubConnectionTransport(
                files: numbers.map { ActualSyncRemoteFile(fileID: "file-\($0)", groupID: "group-\($0)", name: "Budget \($0)") },
                listUserFilesGate: gate
            )
        }
        let gate = StubConnectionWaitGate()
        let parked = server([1, 3], gate: gate)
        // The client built again after the erase answers the reconnect.
        let reconnected = server([1, 4])
        let other = server([9])
        let bundle = try await makeOpenedWritableStoreBundle(
            syncTransportFactory: { _ in RecordingSyncTransport() },
            connectionTransportFactory: { url in
                url.host() == "other.example" ? other : gate.entered.isOpen ? reconnected : parked
            }
        )
        try bundle.keychain.saveActualSyncToken("token")
        let earlier = try makeAppState(for: bundle)
        earlier.settings.serverBudgetList = SavedServerBudgetList(
            serverURLString: "https://sync.example", budgets: [budget(1), budget(2)]
        )
        earlier.settingsStore.save(earlier.settings)
        let state = AppState(settingsStore: earlier.settingsStore, keychain: bundle.keychain, localFirstStore: bundle.store)

        await state.beginForegroundSession()
        #expect(state.budgets == [budget(1), budget(2)])
        #expect(await parked.listUserFilesRequestCount == 0)

        let warmup = try #require(state.budgetDidPresent("group-1"))
        await gate.waitForEntry()
        switch ending {
        case .loads: break
        case .eraseAndReconnect:
            await state.disconnectAndEraseLocalData()
            #expect(state.settingsStore.load().serverBudgetList == nil)
            #expect(await state.saveLocalFirstConnection(serverURLString: "https://sync.example", password: "password"))
        case .serverChange:
            #expect(await state.saveLocalFirstConnection(serverURLString: "https://other.example", password: "password"))
        }
        await gate.release()
        await warmup.value

        let expected = switch ending {
        case .loads: SavedServerBudgetList(serverURLString: "https://sync.example", budgets: [budget(1), budget(3)])
        case .eraseAndReconnect: SavedServerBudgetList(serverURLString: "https://sync.example", budgets: [budget(1), budget(4)])
        case .serverChange: SavedServerBudgetList(serverURLString: "https://other.example", budgets: [budget(9)])
        }
        #expect(state.settingsStore.load().serverBudgetList == expected)
        #expect(state.budgets == expected.budgets)
    }

    enum BudgetPull: CaseIterable, Sendable {
        case compact, wide, wideWhileForegroundDiscoveryIsLoading, retiredDuringReload
    }

    @Test(arguments: BudgetPull.allCases)
    func budgetPullRefreshFindsAnotherBudgetInTheSameForeground(_ pull: BudgetPull) async throws {
        let budgetID = "group-1"
        let month = "2026-07"
        let original = ActualSyncRemoteFile(fileID: "file-1", groupID: budgetID, name: "Writable Budget")
        let added = ActualSyncRemoteFile(fileID: "file-2", groupID: "group-2", name: "Another Budget")
        let overlapsForeground = pull == .wideWhileForegroundDiscoveryIsLoading
        let foregroundStarted = TestLatch()
        let releaseForeground = TestLatch()
        let foregroundAnswered = TestLatch()
        let pullStarted = TestLatch()
        let releasePull = TestLatch()
        defer {
            releaseForeground.trip()
            releasePull.trip()
        }
        let server = StubConnectionTransport()
        await server.setListUserFilesHandler { request in
            switch request {
            case 1:
                foregroundStarted.trip()
                if overlapsForeground {
                    try await releaseForeground.waitOrThrow(timeoutError: LocalFirstTestSyncError.failed)
                }
                foregroundAnswered.trip()
                return [original]
            case 2:
                pullStarted.trip()
                #expect(foregroundAnswered.isOpen)
                try await releasePull.waitOrThrow(timeoutError: LocalFirstTestSyncError.failed)
                return [original, added]
            default:
                throw LocalFirstTestSyncError.failed
            }
        }
        let bundle = try await makeOpenedWritableStoreBundle(
            syncTransportFactory: { _ in RecordingSyncTransport() },
            connectionTransportFactory: { _ in server }
        )
        try bundle.keychain.saveActualSyncToken("token")
        let state = try makeAppState(for: bundle)
        await state.beginForegroundSession()
        defer { state.endForegroundSession() }
        let warmup = try #require(state.budgetDidPresent(budgetID))
        try #require(await foregroundStarted.wait(timeout: TestWait.defaultTimeout))
        if !overlapsForeground {
            await warmup.value
            #expect(state.budgets == [original.actualBudget])
            #expect(await state.refreshLocalFirstData(budgetID: budgetID))
            #expect(await server.listUserFilesRequestCount == 1)
        }

        let compact = BudgetViewModel()
        await compact.selectMonth(month, using: state)
        let repository = BudgetViewportTestRepository()
        await repository.set(BudgetViewportFixtures.loaded(month, budgeted: 100))
        let viewport = BudgetViewportModel(repository: repository)
        await viewport.load(budgetID: budgetID, anchorMonth: month)
        let wide = BudgetWorkspaceActions(viewport: viewport)
        await repository.set(BudgetViewportFixtures.loaded(month, budgeted: 200))
        let compactRevision = compact.refreshCoalescer.cursor.shownRevision
        let retires = pull == .retiredDuringReload
        let visibleRead = overlapsForeground || retires ? await repository.block(month) : nil
        // Park the forced sync while it refreshes the store's month, before
        // the screen reloads it. SwiftUI can end the gesture at this point.
        let syncing = TestLatch()
        let finishSync = TestLatch()
        if pull == .compact {
            bundle.store.seams.readPublicationHook = { site in
                guard site == .budgetMonth else { return }
                syncing.trip()
                await finishSync.wait()
            }
        }
        let refresh = Task {
            if pull == .compact {
                await compact.refresh(using: state)
            } else {
                await wide.refresh(using: state)
            }
        }
        if pull == .compact {
            let began = await syncing.wait(timeout: TestWait.defaultTimeout)
            bundle.store.seams.readPublicationHook = nil
            refresh.cancel()
            finishSync.trip()
            try #require(began)
        }
        if let visibleRead {
            let began = await visibleRead.wait(timeout: TestWait.defaultTimeout)
            if retires { bundle.store.closeOpenBudget() }
            await repository.release(month)
            releaseForeground.trip()
            try #require(began)
        }
        if retires {
            releasePull.trip()
            await refresh.value
            #expect(await server.listUserFilesRequestCount == 1)
            #expect(state.budgets == [original.actualBudget])
            return
        }
        try #require(await pullStarted.wait(timeout: TestWait.defaultTimeout))
        #expect(state.budgets == [original.actualBudget])
        if pull == .compact {
            #expect(compact.selectedMonth == month)
            #expect(compact.refreshCoalescer.cursor.shownRevision > compactRevision)
        } else {
            #expect(viewport.anchorMonth == month)
            #expect(viewport.snapshot(for: month)?.month.totalBudgeted == 200)
        }
        releasePull.trip()
        await refresh.value
        await warmup.value

        let expected = [original.actualBudget, added.actualBudget]
        #expect(state.budgets == expected)
        #expect(bundle.store.cachedBudgets == expected)
        #expect(state.settingsStore.load().serverBudgetList?.budgets == expected)
        #expect(state.settings.selectedBudgetID == budgetID)
        #expect(state.selectedBudget?.syncID == budgetID)
        await state.refreshServerBudgetListQuietly()
        #expect(await server.listUserFilesRequestCount == 2)

        // The next pull syncs successfully, but its list request fails quietly.
        await compact.refresh(using: state)
        #expect(await server.listUserFilesRequestCount == 3)
        #expect(state.budgets == expected)
        #expect(state.settingsStore.load().serverBudgetList?.budgets == expected)
        #expect(state.connectionStatus == .online)
        #expect(state.lastErrorMessage == nil)
    }
}
