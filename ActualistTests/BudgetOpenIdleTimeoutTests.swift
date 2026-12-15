import Foundation
import Testing
@testable import Actualist

/// Concurrency 5.5c (audit CA-19): the picker's open uses an idle timeout, a
/// cancelled caller cancels the download, and a cancelled switch leaves the
/// previous budget open.
@MainActor
struct BudgetOpenIdleTimeoutTests {
    private let fixtures = LocalFirstActualStoreTests()
    private static let timeoutMessage =
        "Opening this budget is taking too long. Check your connection and try again."

    private func target() -> (budget: ActualBudget, remote: ActualSyncRemoteFile) {
        (
            ActualBudget(budgetID: "file-2", cloudFileId: "file-2", groupId: "group-2", name: "Budget 2", state: nil),
            ActualSyncRemoteFile(fileID: "file-2", groupID: "group-2", name: "Budget 2")
        )
    }

    private func readyState(
        server: StubConnectionTransport, remote: ActualSyncRemoteFile
    ) async throws -> (AppState, LocalFirstActualStoreTests.OpenedWritableStoreBundle) {
        let bundle = try await fixtures.makeOpenedWritableStoreBundle(
            syncTransportFactory: { _ in RecordingSyncTransport() },
            connectionTransportFactory: { _ in server }
        )
        try bundle.keychain.saveActualSyncToken("token")
        let appState = try fixtures.makeAppState(for: bundle)
        appState.selectedBudget = bundle.budget
        appState.setupPhase = .ready
        appState.connectionStatus = .online
        return (appState, bundle)
    }

    @Test func aStalledOpenIsCancelledAfterTheIdleWindowAndReportsTheTimeout() async throws {
        let (budget, remote) = target()
        let server = StubConnectionTransport(files: [remote], downloadDelay: .seconds(30))
        let (appState, _) = try await readyState(server: server, remote: remote)
        let picker = BudgetPickerViewModel(openIdleTimeout: .milliseconds(300))

        picker.selectBudget(budget, using: appState)
        await picker.openTask?.value

        #expect(picker.openState == .failed(message: Self.timeoutMessage))
        let cancelled = await server.downloadCancelled.wait(timeout: TestWait.defaultTimeout)
        #expect(cancelled)
    }

    @Test func aSlowOpenThatKeepsMakingProgressIsNotTimedOut() async throws {
        let (budget, remote) = target()
        // 1.2 s in total, but a tick every 200 ms: never idle for the 600 ms window.
        let server = StubConnectionTransport(
            files: [remote], downloadDelay: .milliseconds(1_200), downloadProgressTicks: 6
        )
        let (appState, _) = try await readyState(server: server, remote: remote)
        let picker = BudgetPickerViewModel(openIdleTimeout: .milliseconds(600))

        picker.selectBudget(budget, using: appState)
        await picker.openTask?.value

        #expect(picker.openState != .failed(message: Self.timeoutMessage))
    }

    @Test func aReplacedOpenCancelsTheDownloadOfTheOneItReplaced() async throws {
        let (budget, remote) = target()
        let server = StubConnectionTransport(files: [remote], downloadDelay: .seconds(30))
        let (appState, _) = try await readyState(server: server, remote: remote)
        let picker = BudgetPickerViewModel(openIdleTimeout: .seconds(120))

        picker.selectBudget(budget, using: appState)
        let started = await server.downloadStarted.wait(timeout: .seconds(20))
        #expect(started)
        // A newer open replaces the first; the first one's download must stop.
        picker.selectBudget(budget, using: appState)

        let cancelled = await server.downloadCancelled.wait(timeout: TestWait.defaultTimeout)
        #expect(cancelled, "the replaced open kept downloading")
        picker.openTask?.cancel()
        appState.budgetSessionTransitions.cancel()
    }

    /// Cancelled during the download, the previous budget was never closed.
    /// Cancelled once the new copy replaced it, the previous budget opens again,
    /// bound to the server with its caches.
    @Test(arguments: [false, true])
    func aCancelledSwitchLeavesThePreviousBudgetOpen(afterSwap: Bool) async throws {
        let (budget, remote) = target()
        let archive = try fixtures.makeArchiveData(databaseURL: fixtures.makeSQLiteFixture())
        let server = StubConnectionTransport(
            files: [remote], downloadData: archive, downloadDelay: afterSwap ? .zero : .seconds(30)
        )
        let (appState, bundle) = try await readyState(server: server, remote: remote)
        bundle.store.openedServerURLString = "https://sync.example"
        await bundle.store.budgetLaunch.warmLaunchCaches(budgetID: "group-1")
        let database = bundle.store.database
        #expect(bundle.store.isOpen(budgetID: "group-1"))
        // What the picker's watchdog does when the open stalls.
        var cancelled = false
        if afterSwap {
            bundle.store.seams.budgetOpenSuspension = {
                guard !cancelled else { return }
                cancelled = true
                #expect(bundle.store.isOpen(budgetID: "group-2"))
                appState.budgetSessionTransitions.cancel()
            }
        }

        let select = Task { await appState.selectBudgetForCurrentBackend(budget) }
        if !afterSwap {
            let started = await server.downloadStarted.wait(timeout: .seconds(20))
            #expect(started)
            #expect(bundle.store.isOpen(budgetID: "group-1"))
            appState.budgetSessionTransitions.cancel()
        }
        _ = await select.value

        #expect(cancelled == afterSwap)
        #expect(bundle.store.isOpen(budgetID: "group-1"))
        #expect((bundle.store.database === database) != afterSwap)
        #expect(bundle.store.openedServerURLString == "https://sync.example")
        #expect(!bundle.store.accounts.accountDisplays(budgetID: "group-1").isEmpty)
        #expect(appState.setupPhase == .ready)
        #expect(appState.selectedBudget?.syncID == "group-1")
        #expect(appState.settings.selectedBudgetID == "group-1")
        #expect(appState.connectionStatus == .online)
    }
}
