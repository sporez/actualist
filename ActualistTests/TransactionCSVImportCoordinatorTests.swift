import Foundation
import Testing
@testable import Actualist

@MainActor
final class FakeTransactionCSVImportRepository: TransactionCSVImportRepositoryProtocol {
    private(set) var prepareCallCount = 0
    private(set) var applyRequests: [TransactionCSVImportApplyRequest] = []
    var applyError: (any Error)?
    var applyResult = TransactionCSVImportApplyResult(insertedCount: 1, updatedCount: 0)
    var rowsWithSkippedRules: Set<Int> = []
    var outcomes: [TransactionCSVImportReviewRow.Outcome] = [
        .insert(FakeTransactionCSVImportRepository.sampleCandidate, isTransfer: false)
    ]

    static let sampleCandidate = BankSyncReconciliation.Candidate(
        financialID: nil, dayID: "20260927", amountMinorUnits: -100, payeeID: nil,
        payeeName: "Sample Market", notes: nil, categoryID: nil, cleared: false, importedPayee: "Sample Market"
    )

    func prepareTransactionCSVImport(
        _ request: TransactionCSVImportPreparationRequest
    ) async throws -> TransactionCSVImportReview {
        prepareCallCount += 1
        let rows = outcomes.enumerated().map { index, outcome in
            TransactionCSVImportReviewRow(
                row: TransactionCSVImportRow(
                    id: "csv-row-\(index + 1)",
                    sourceLine: index + 1,
                    dateText: "2026-09-27",
                    amountMinorUnits: -100,
                    payeeName: "Sample Market",
                    notes: nil,
                    categoryName: nil,
                    cleared: nil,
                    importedID: nil
                ),
                outcome: outcome,
                skippedUnsupportedRule: rowsWithSkippedRules.contains(index)
            )
        }
        return TransactionCSVImportReview(rows: rows, sessionGeneration: 7)
    }

    func applyTransactionCSVImport(
        _ request: TransactionCSVImportApplyRequest
    ) async throws -> TransactionCSVImportApplyResult {
        applyRequests.append(request)
        if let applyError { throw applyError }
        return applyResult
    }
}

@MainActor
struct TransactionCSVImportCoordinatorTests {
    private func writeCSV(_ text: String = "Date,Payee,Amount\n2026-09-27,Sample Market,-1.00\n") throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appending(path: "csv-coordinator-\(UUID().uuidString).csv")
        try Data(text.utf8).write(to: url)
        return url
    }

    @Test func reviewSummaryCountsReconciledSkipsSeparatelyFromDuplicates() async throws {
        let repository = FakeTransactionCSVImportRepository()
        repository.outcomes = [
            .insert(FakeTransactionCSVImportRepository.sampleCandidate, isTransfer: false), .unchanged, .reconciled,
        ]
        let coordinator = TransactionCSVImportCoordinator()
        await coordinator.load(
            contentsOf: try writeCSV(),
            accountID: "checking",
            budgetID: "group-1",
            repository: repository
        )
        let counts = Dictionary(uniqueKeysWithValues: coordinator.summaryLines.map { ($0.title, $0.count) })
        #expect(counts["New transactions"] == 1)
        #expect(counts["Duplicates left unchanged"] == 1)
        #expect(counts["Matches reconciled transactions"] == 1)
    }

    @Test func reviewWarnsOnlyWhileTheAffectedRowIsIncluded() async throws {
        let repository = FakeTransactionCSVImportRepository()
        repository.rowsWithSkippedRules = [0]
        let coordinator = TransactionCSVImportCoordinator()
        let file = try writeCSV()
        defer { try? FileManager.default.removeItem(at: file) }
        await coordinator.load(contentsOf: file, accountID: "checking", budgetID: "group-1", repository: repository)
        guard case .reviewing(let review) = coordinator.state else {
            Issue.record("Expected a CSV review")
            return
        }
        let row = try #require(review.rows.first)
        #expect(coordinator.skippedRuleNotice == SkippedRuleNotice.message)
        #expect(coordinator.canSubmit)
        coordinator.toggleIncluded(row)
        #expect(coordinator.skippedRuleNotice == nil)
        coordinator.toggleIncluded(row)
        #expect(coordinator.skippedRuleNotice == SkippedRuleNotice.message)
    }

    @Test func onImportedRunsOnceAfterACommittedImport() async throws {
        let repository = FakeTransactionCSVImportRepository()
        let coordinator = TransactionCSVImportCoordinator()
        await coordinator.load(
            contentsOf: try writeCSV(),
            accountID: "checking",
            budgetID: "group-1",
            repository: repository
        )
        var importedCount = 0
        await coordinator.submit(repository: repository, onImported: { importedCount += 1 })
        #expect(importedCount == 1)
        #expect(coordinator.state == .idle)
        #expect(coordinator.importFeedback == 1)
        // The apply request carries the review's session generation.
        #expect(repository.applyRequests.map(\.sessionGeneration) == [7])
    }

    @Test func importThatChangedNothingClosesWithoutFeedback() async throws {
        let repository = FakeTransactionCSVImportRepository()
        repository.applyResult = TransactionCSVImportApplyResult(insertedCount: 0, updatedCount: 0)
        let coordinator = TransactionCSVImportCoordinator()
        await coordinator.load(
            contentsOf: try writeCSV(),
            accountID: "checking",
            budgetID: "group-1",
            repository: repository
        )
        await coordinator.submit(repository: repository)
        #expect(coordinator.state == .idle)
        #expect(!coordinator.isPresenting)
        #expect(coordinator.importFeedback == 0)
    }

    @Test func onImportedDoesNotRunWhenTheImportFails() async throws {
        let repository = FakeTransactionCSVImportRepository()
        repository.applyError = TransactionCSVImportError.matchChanged(line: 1)
        let coordinator = TransactionCSVImportCoordinator()
        await coordinator.load(
            contentsOf: try writeCSV(),
            accountID: "checking",
            budgetID: "group-1",
            repository: repository
        )
        var importedCount = 0
        await coordinator.submit(repository: repository, onImported: { importedCount += 1 })
        #expect(importedCount == 0)
        #expect(coordinator.importFeedback == 0)
        #expect(coordinator.failureMessage?.contains("Nothing was imported") == true)
    }

    @Test func reviewStatesThatImportCannotBeUndone() async throws {
        let repository = FakeTransactionCSVImportRepository()
        let coordinator = TransactionCSVImportCoordinator()
        #expect(coordinator.reviewNotice == nil)
        await coordinator.load(
            contentsOf: try writeCSV(),
            accountID: "checking",
            budgetID: "group-1",
            repository: repository
        )
        #expect(coordinator.reviewNotice == "Imported transactions cannot be undone.")
        await coordinator.submit(repository: repository)
        #expect(coordinator.reviewNotice == nil)
    }
}
