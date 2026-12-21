import Foundation
import Observation

/// What the repair reports, in Actual's words (`RepairTransactions.tsx`,
/// `renderResults`), in Actual's order. A mismatched split cannot be repaired
/// automatically, so it is listed by date and makes the whole message an error.
struct SplitRepairSummary: Equatable {
    let message: String
    let hasMismatchedSplits: Bool

    init(_ result: SplitTransactionRepairResult) {
        hasMismatchedSplits = !result.mismatchedDates.isEmpty
        var lines: [String] = []
        if result.blankPayeeCount > 0 {
            lines.append("Fixed \(result.blankPayeeCount) splits with a blank payee.")
        }
        if result.clearedCount > 0 {
            lines.append("Fixed \(result.clearedCount) splits with the wrong cleared flag.")
        }
        if result.deletedCount > 0 {
            lines.append("Fixed \(result.deletedCount) splits that weren't properly deleted.")
        }
        if result.nonParentErrorsFixedCount > 0 {
            lines.append("Fixed \(result.nonParentErrorsFixedCount) non-split transactions with split errors.")
        }
        if result.transfersFixedCount > 0 {
            lines.append("Fixed \(result.transfersFixedCount) transfers.")
        }
        if hasMismatchedSplits {
            let dates = result.mismatchedDates.map { "- \($0)" }.joined(separator: "\n")
            lines.append(
                "Found \(result.mismatchedDates.count) split transactions with mismatched amounts on the below dates. Please review them manually:\n\(dates)"
            )
        }
        if result.parentCategoriesFixedCount > 0 {
            lines.append("Fixed \(result.parentCategoriesFixedCount) split transactions with non-null category.")
        }
        message = lines.isEmpty ? "No split transactions found needing repair." : lines.joined(separator: "\n")
    }
}

/// The run state of Settings → Budget & Data → Split Transactions and
/// Transfers. The repair itself is the store's; this holds only what the
/// sheet shows.
@MainActor
@Observable
final class SplitRepairViewModel {
    enum State: Equatable {
        case idle
        case running
        case finished(SplitRepairSummary)
        case failed(message: String)
    }

    static let failureMessage = "Split transactions were not repaired. Try again."

    private(set) var state: State = .idle

    var isRunning: Bool { state == .running }

    /// A reopened sheet starts clean unless a run is still going.
    func prepare() {
        if !isRunning { state = .idle }
    }

    func repair(budgetID: String, repository: any SplitRepairRepositoryProtocol) async {
        guard !isRunning else { return }
        state = .running
        do {
            let result = try await repository.repairSplitTransactionsAndRefresh(budgetID: budgetID)
            state = .finished(SplitRepairSummary(result))
        } catch {
            state = error.isCancellation
                ? .idle
                : .failed(message: error.sanitizedMessage(fallback: Self.failureMessage))
        }
    }
}
