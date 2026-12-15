import Foundation

/// Runs one budget open under an idle watchdog. The open
/// is cancelled when a whole `idleTimeout` passes with no `BudgetOpenProgress`
/// tick: a black-holed connection can hold an idle socket well past the
/// download's 30 s request timeout, and without a limit the screen waits
/// forever. A slow download that keeps moving is allowed to finish.
///
/// The open runs on the session-transition owner task, which a cancelled
/// caller cannot cancel, so `cancel` must cancel that transition. A cancelled
/// caller cancels it the same way.
enum BudgetOpenWatchdog {
    static let stallMessage = "Opening this budget is taking too long. Check your connection and try again."

    struct Result {
        let outcome: BudgetOpenOutcome
        /// The watchdog cancelled the open, as opposed to the caller or the user.
        let didStall: Bool
    }

    @MainActor
    static func run(
        idleTimeout: Duration,
        cancel: @escaping @MainActor @Sendable () -> Void,
        open: @escaping @MainActor () async -> BudgetOpenOutcome
    ) async -> Result {
        let progress = BudgetOpenProgress()
        let work = Task { @MainActor in
            await BudgetOpenProgress.$current.withValue(progress) { await open() }
        }
        let watchdog = Task { @MainActor in
            var lastTicks = progress.ticks
            while true {
                do { try await Task.sleep(for: idleTimeout) } catch { return }
                // A sleep that finished before `cancel()` still runs on a busy main actor.
                guard !Task.isCancelled else { return }
                let ticks = progress.ticks
                if ticks == lastTicks {
                    progress.markStalled()
                    work.cancel()
                    cancel()
                    return
                }
                lastTicks = ticks
            }
        }
        let outcome = await withTaskCancellationHandler {
            await work.value
        } onCancel: {
            Task { @MainActor in
                work.cancel()
                cancel()
            }
        }
        watchdog.cancel()
        return Result(outcome: outcome, didStall: progress.didStall)
    }
}
