import Foundation
import Testing
@testable import Actualist

@MainActor
struct SplitRepairViewModelTests {
    // Actual has no oracle for this tool; wording and order come from its Settings repair component.
    @Test func finishedRunWordsEveryCountAndAFailureShowsTheSaveFallback() async {
        let viewModel = SplitRepairViewModel()
        let repository = FakeSplitRepairRepository(outcomes: [
            .success(SplitTransactionRepairResult(
                blankPayeeCount: 2, clearedCount: 1, deletedCount: 3, transfersFixedCount: 4,
                nonParentErrorsFixedCount: 5, parentCategoriesFixedCount: 6,
                mismatchedDates: ["2026-08-07", "2026-09-01"]
            )),
            .success(SplitTransactionRepairResult()),
            .failure(LocalFirstError.invalidLocalWrite("internal detail")),
        ])

        await viewModel.repair(budgetID: "b", repository: repository)
        #expect(viewModel.finishedSummary?.hasMismatchedSplits == true)
        #expect(viewModel.finishedSummary?.message == """
                Fixed 2 splits with a blank payee.
                Fixed 1 splits with the wrong cleared flag.
                Fixed 3 splits that weren't properly deleted.
                Fixed 5 non-split transactions with split errors.
                Fixed 4 transfers.
                Found 2 split transactions with mismatched amounts on the below dates. Please review them manually:
                - 2026-08-07
                - 2026-09-01
                Fixed 6 split transactions with non-null category.
                """)

        await viewModel.repair(budgetID: "b", repository: repository)
        #expect(viewModel.finishedSummary?.message == "No split transactions found needing repair.")
        #expect(viewModel.finishedSummary?.hasMismatchedSplits == false)

        await viewModel.repair(budgetID: "b", repository: repository)
        #expect(viewModel.state == .failed(message: SplitRepairViewModel.failureMessage))
        viewModel.prepare()
        #expect(viewModel.state == .idle)
    }
}

private extension SplitRepairViewModel {
    var finishedSummary: SplitRepairSummary? {
        if case let .finished(summary) = state { summary } else { nil }
    }
}

@MainActor
private final class FakeSplitRepairRepository: SplitRepairRepositoryProtocol {
    private var outcomes: [Result<SplitTransactionRepairResult, Error>]

    init(outcomes: [Result<SplitTransactionRepairResult, Error>]) {
        self.outcomes = outcomes
    }

    func repairSplitTransactionsAndRefresh(budgetID: String) async throws -> SplitTransactionRepairResult {
        try outcomes.removeFirst().get()
    }
}
