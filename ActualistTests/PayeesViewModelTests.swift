import Foundation
import Testing
@testable import Actualist

@Suite("Payees view model")
@MainActor
struct PayeesViewModelTests {
    private let fixtures = LocalFirstActualStoreTests()

    @Test func secondTriggerWhileAWriteRunsIsRefusedAndOnlyOneWriteHappens() async throws {
        // With no sync token, pulling to refresh cannot publish a newer revision.
        let bundle = try await fixtures.makeOpenedWritableStoreBundle()
        let appState = try fixtures.makeAppState(for: bundle)
        let model = PayeesViewModel()
        let revision = appState.dataRevision(of: PayeesViewModel.followedCaches)
        let entered = TestLatch()
        let release = TestLatch()
        #expect(model.isLoading)
        bundle.store.seams.payeeSnapshotReadHook = { _ in
            #expect(model.isLoading)
            entered.trip()
            #expect(await release.wait(timeout: TestWait.defaultTimeout))
        }
        let initial = Task { await model.load(using: appState) }
        #expect(await entered.wait(timeout: TestWait.defaultTimeout) { release.trip() })
        initial.cancel()
        release.trip()
        await initial.value
        #expect(model.isLoading)
        #expect(model.errorMessage == nil)
        bundle.store.seams.payeeSnapshotReadHook = nil
        await model.refresh(using: appState)
        #expect(appState.dataRevision(of: PayeesViewModel.followedCaches) == revision)
        #expect(!model.isLoading)
        #expect(!model.snapshot.payees.isEmpty)

        let first = Task { await model.create(name: "Alpha Payee", using: appState) }
        let second = Task { await model.create(name: "Beta Payee", using: appState) }
        let results = [await first.value, await second.value]

        try await bundle.store.payees.refreshPayeeManagementSnapshot(budgetID: "group-1")
        let names = try #require(bundle.store.payees.cachedPayeeManagementSnapshot(budgetID: "group-1")).payees.map(\.name)
        #expect(results == [true, false])
        #expect(names.contains("Alpha Payee"))
        #expect(!names.contains("Beta Payee"))
        #expect(!model.isSubmitting)
        #expect(model.successFeedback == 1)

        bundle.store.seams.payeeSnapshotReadHook = { [weak store = bundle.store] _ in
            store?.seams.payeeSnapshotReadHook = nil
            throw LocalFirstTestSyncError.failed
        }
        #expect(await model.create(name: "Gamma Payee", using: appState))
        #expect(model.snapshot.payees.contains { $0.name == "Gamma Payee" })
    }
}
