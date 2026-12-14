import Foundation
import Testing
@testable import Actualist

/// The alert's timing against what is on screen, and the download's steps.
/// `SyncResetRecoveryTests` runs the real store through the same coordinator.
@MainActor
struct SyncResetCoordinatorTests {
    @Test func aDueAlertWaitsUntilItsHostsScreenIsFree() {
        let coordinator = SyncResetCoordinator()
        coordinator.report(.needsUpload, budgetID: "budget-1")
        #expect(coordinator.state == .idle)
        coordinator.report(.reset, budgetID: "budget-1")
        let due = SyncResetCoordinator.State.due(budgetID: "budget-1")

        func shown(host: Int, presented: Int?, selected: String = "budget-1") -> SyncResetCoordinator.State? {
            coordinator.presentableState(hostDepth: host, presentedDepth: presented, selectedBudgetID: selected)
        }
        // The root shell waits under a sheet or Settings, Settings under a
        // sheet, and nothing shows while the app is not in the foreground.
        #expect(shown(host: 0, presented: 1) == nil)
        #expect(shown(host: 1, presented: 2) == nil)
        #expect(shown(host: 0, presented: nil) == nil)
        #expect(shown(host: 0, presented: 0, selected: "budget-2") == nil)
        #expect(shown(host: 1, presented: 1) == due)
        #expect(shown(host: 0, presented: 0) == due)
    }

    enum Step: CaseIterable { case needsPassword, wrongPassword, failed, cancelled, downloaded }

    @Test(arguments: Step.allCases)
    func downloadSteps(step: Step) async {
        let coordinator = SyncResetCoordinator()
        let transitions = BudgetSessionTransitionCoordinator()
        let cancelled = TestLatch()
        let rolledBack = TestLatch()
        let download = Task {
            await coordinator.download(
                budgetID: "budget-1",
                encryptionPassword: step == .wrongPassword ? "wrong" : nil,
                selectedBudgetID: "budget-1"
            ) { _ in
                await transitions.run(.reimport, budgetID: "budget-1") { () -> BudgetOpenOutcome in
                    switch step {
                    case .needsPassword, .wrongPassword:
                        return SyncResetCoordinator.outcome(after: LocalFirstError.invalidEncryptionPassword)
                    case .failed:
                        return SyncResetCoordinator.outcome(after: LocalFirstError.missingImportedDatabase)
                    case .cancelled:
                        await withTaskCancellationHandler { await cancelled.wait() } onCancel: { cancelled.trip() }
                        await rolledBack.wait()
                        return SyncResetCoordinator.outcome(after: CancellationError())
                    case .downloaded:
                        return .opened
                    }
                } ?? .busy
            }
        }

        if step == .cancelled {
            await ObservedTestState { transitions.isTransitionInFlight }.wait()
            guard case .downloading(let current) = coordinator.state else {
                Issue.record("Expected the download cover")
                return
            }
            // A Cancel left over from another download changes nothing.
            coordinator.cancel(.init(id: UUID(), budgetID: "budget-1"), transitions: transitions)
            #expect(!cancelled.isOpen)
            coordinator.cancel(current, transitions: transitions)
            await cancelled.wait()
            #expect(transitions.isTransitionInFlight)
            #expect(coordinator.state == .downloading(.init(id: current.id, budgetID: "budget-1", isCancelling: true)))
            rolledBack.trip()
        }

        let downloaded = await download.value
        #expect(downloaded == (step == .downloaded))
        #expect(!transitions.isTransitionInFlight)
        let expected: SyncResetCoordinator.State = switch step {
        case .needsPassword: .needsPassword(budgetID: "budget-1", error: nil)
        case .wrongPassword:
            .needsPassword(budgetID: "budget-1", error: LocalFirstError.invalidEncryptionPassword.userFacingMessage)
        case .failed:
            .failed(budgetID: "budget-1", message: "\(LocalFirstError.missingImportedDatabase.userFacingMessage ?? "") Your copy on this device has not changed.")
        case .cancelled, .downloaded: .idle
        }
        #expect(coordinator.state == expected)
    }
}
