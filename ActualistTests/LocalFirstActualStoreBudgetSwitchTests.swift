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
}
