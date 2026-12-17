import Foundation
import Testing
@testable import Actualist

@MainActor
final class FakeTransactionCSVImportRepository: TransactionCSVImportRepositoryProtocol {
    private(set) var prepareCallCount = 0
    private(set) var applyRequests: [TransactionCSVImportApplyRequest] = []
    var prepare: ((TransactionCSVImportPreparationRequest) async throws -> TransactionCSVImportReview)?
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
        if let prepare { return try await prepare(request) }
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

    // Oracle gap: a failed row can be corrected in the same file, and cancelling
    // another settings edit must keep the last accepted review and its selections.
    @Test func correctionRebuildsTheReviewAndCancelRestoresIt() async throws {
        let file = try writeCSV("Date,Posted,Payee,Amount,Notes\nbad,03/04/2026,Market,42.37,Receipt\n")
        defer { try? FileManager.default.removeItem(at: file) }
        let bundle = try await LocalFirstActualStoreTests().makeOpenedWritableStoreBundle(
            additionalFixtureSQL: TransactionCSVImportRevalidationTests.fixtureSQL
        )
        let repository = bundle.store.transactionCSV
        let coordinator = TransactionCSVImportCoordinator()
        await coordinator.load(contentsOf: file, accountID: "checking", budgetID: "group-1", repository: repository)
        guard case .configuring(let editor, nil) = coordinator.state else {
            Issue.record("Expected a correctable date")
            return
        }
        #expect(!coordinator.canSubmit)
        editor.selectColumn(1, for: .date)
        editor.setDateFormat(.ddMMyyyy)
        editor.setFlipAmount(true)
        editor.clearTransactions = false
        editor.importNotes = false
        await coordinator.reviewSettings(repository: repository)
        guard case .reviewing(let review) = coordinator.state else {
            Issue.record("Expected a review")
            return
        }
        let row = try #require(review.rows.first)
        #expect(row.row.dateText == "2026-04-03")
        #expect(row.row.amountMinorUnits == -4237)
        #expect(row.row.cleared == false)
        #expect(row.row.notes == nil)
        coordinator.toggleIncluded(row)
        coordinator.editSettings()
        guard case .configuring(let next, _) = coordinator.state else {
            Issue.record("Expected settings from the review")
            return
        }
        next.setFlipAmount(false)
        coordinator.cancelSettings()
        #expect(coordinator.state == .reviewing(review))
        #expect(!coordinator.isIncluded(row))
    }

    // Oracle gap: review choices, reparse and cancellation must agree with submission.
    @Test func matchedRowChoicesAndDateCutoffFollowTheReview() async throws {
        let file = try writeCSV("Date,Payee,Amount\n2026-07-03,Sample,-123.45\n2026-07-03,Sample,-123.45\n")
        defer { try? FileManager.default.removeItem(at: file) }
        let bundle = try await LocalFirstActualStoreTests().makeOpenedWritableStoreBundle(
            additionalFixtureSQL: TransactionCSVImportRevalidationTests.fixtureSQL
        )
        let repository = bundle.store.transactionCSV
        let coordinator = TransactionCSVImportCoordinator()
        await coordinator.load(contentsOf: file, accountID: "checking", budgetID: "group-1", repository: repository)
        guard case .reviewing(let review) = coordinator.state else { Issue.record("Missing review"); return }
        let match = try #require(review.rows.first { $0.outcome.kind == .update })
        #expect(coordinator.summary?.insert == 1)
        coordinator.choose(.skip, for: match)
        #expect(coordinator.summary?.insert == 1)
        #expect(coordinator.summary?.update == 0)
        #expect(coordinator.summary?.excluded == 1)
        coordinator.choose(.addAsNew, for: match)
        #expect(coordinator.summary?.insert == 2)
        coordinator.editSettings()
        coordinator.cancelSettings()
        #expect(coordinator.choice(for: match) == .addAsNew)
        coordinator.editSettings()
        guard case .configuring(let editor, _) = coordinator.state else { Issue.record("Missing editor"); return }
        editor.startDateEnabled = true
        editor.startDate = try #require(ActualDateOnly.noonDate(fromDayID: "2026-07-04"))
        await coordinator.reviewSettings(repository: repository)
        #expect(!coordinator.canSubmit)
        #expect(coordinator.summary?.insert == 0)
        coordinator.editSettings()
        guard case .configuring(let retry, _) = coordinator.state else { Issue.record("Missing editor"); return }
        retry.startDateEnabled = false
        await coordinator.reviewSettings(repository: repository)
        #expect(coordinator.choice(for: match) == .automatic)
        #expect(coordinator.summary?.update == 1)
        coordinator.choose(.addAsNew, for: match)
        let capture = FakeTransactionCSVImportRepository()
        await coordinator.submit(repository: capture)
        #expect(capture.applyRequests.first?.rows.map(\.outcome.kind) == [.insert, .insert])
    }

    // Oracle gap: a reparse may finish after the sheet closes and a new file opens.
    @Test func lateReparseCannotReplaceAnotherFile() async throws {
        let file = try writeCSV()
        defer { try? FileManager.default.removeItem(at: file) }
        let repository = FakeTransactionCSVImportRepository()
        let coordinator = TransactionCSVImportCoordinator()
        let entered = TestLatch()
        let release = TestLatch()
        repository.prepare = { request in
            let parsed = try await TransactionCSVImportPipeline.prepare(
                from: request.data, settings: request.settings ?? ImportSettings(), generation: 7
            )
            if request.settings != nil {
                #expect(request.sessionGeneration == 7)
                entered.trip()
                await release.wait()
                #expect(Task.isCancelled)
            }
            return TransactionCSVImportReview(rows: [], sessionGeneration: 7, configuration: parsed.configuration)
        }
        await coordinator.load(contentsOf: file, accountID: "checking", budgetID: "group-1", repository: repository)
        coordinator.editSettings()
        let task = Task { await coordinator.reviewSettings(repository: repository) }
        let started = await entered.wait(timeout: TestWait.defaultTimeout) { release.trip() }
        #expect(started)
        coordinator.reset()
        repository.prepare = nil
        await coordinator.load(contentsOf: file, accountID: "other", budgetID: "group-1", repository: repository)
        release.trip()
        await task.value
        #expect(coordinator.canSubmit)
        repository.applyError = CancellationError()
        await coordinator.submit(repository: repository)
        #expect(coordinator.state == .idle)
        #expect(coordinator.importFeedback == 0)
        #expect(repository.applyRequests.map(\.accountID) == ["other"])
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

    @Test func aCommittedImportClosesWithFeedback() async throws {
        let repository = FakeTransactionCSVImportRepository()
        let coordinator = TransactionCSVImportCoordinator()
        await coordinator.load(
            contentsOf: try writeCSV(),
            accountID: "checking",
            budgetID: "group-1",
            repository: repository
        )
        await coordinator.submit(repository: repository)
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

    @Test func aFailedImportSaysNothingWasImported() async throws {
        let repository = FakeTransactionCSVImportRepository()
        repository.applyError = TransactionCSVImportError.matchChanged(line: 1)
        let coordinator = TransactionCSVImportCoordinator()
        await coordinator.load(
            contentsOf: try writeCSV(),
            accountID: "checking",
            budgetID: "group-1",
            repository: repository
        )
        await coordinator.submit(repository: repository)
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
