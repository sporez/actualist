import Foundation
import Observation

@MainActor
@Observable
final class TransactionCSVExportWorkflow {
    enum State: Equatable {
        case idle
        case exporting
        case ready(TransactionCSVExport)
        case failed(String)
    }

    private(set) var state: State = .idle
    @ObservationIgnored private var generation = OperationGeneration()

    func export(
        budgetID: String,
        accountID: String,
        repository: any TransactionCSVExportRepositoryProtocol
    ) async {
        let requestGeneration = generation.begin()
        state = .exporting
        do {
            let result = try await repository.exportTransactionsCSV(
                TransactionCSVExportRequest(
                    budgetID: budgetID,
                    accountID: accountID,
                    query: TransactionFeedQuery()
                )
            )
            guard generation.isCurrent(requestGeneration, requiringNotCancelled: false) else { return }
            // A cancelled task must not strand `.exporting`.
            state = Task.isCancelled ? .idle : .ready(result)
        } catch {
            guard generation.isCurrent(requestGeneration, requiringNotCancelled: false) else { return }
            guard !Task.isCancelled, !error.isCancellation else {
                state = .idle
                return
            }
            state = .failed("The CSV could not be prepared. Your budget has not been changed.")
        }
    }

    func cancel() {
        generation.begin()
        state = .idle
    }
}
