import Foundation
import Observation

/// Owns the transaction file import workflow state: file read, parse/match preparation,
/// per-row review inclusion, submission, and completion. Views call intents
/// and display state; no money math or payload decisions live in the view.
@MainActor
@Observable
final class TransactionCSVImportCoordinator {
    enum State: Equatable {
        case idle
        case loading
        case configuring(TransactionCSVSettingsEditor, previous: TransactionCSVImportReview?)
        case reviewing(TransactionCSVImportReview)
        case submitting(TransactionCSVImportReview)
        case failed(String)
    }

    private(set) var state: State = .idle
    /// Bumped once per import that wrote rows; the host plays the success
    /// haptic from it because the review sheet closes on commit. An import
    /// that changed nothing closes silently.
    private(set) var importFeedback = 0
    typealias Choice = TransactionCSVImportReviewRow.Choice
    private var choices: [String: Choice] = [:]
    @ObservationIgnored private var generation = OperationGeneration()
    @ObservationIgnored private var source: TransactionCSVImportPreparationRequest?
    @ObservationIgnored private var preparation: Task<TransactionCSVImportReview, Error>?

    @ObservationIgnored private let maxFileBytes: Int

    init(maxFileBytes: Int = TransactionCSVImportLimits.maxFileBytes) {
        self.maxFileBytes = maxFileBytes
    }

    var failureMessage: String? {
        if case .failed(let message) = state { return message }
        return nil
    }

    /// Import is not recorded in History and has no Undo yet (plan D5), so the
    /// review states it before the user commits.
    var reviewNotice: String? {
        guard case .reviewing = state else { return nil }
        return "Imported transactions cannot be undone."
    }

    var skippedRuleNotice: String? {
        let review: TransactionCSVImportReview
        switch state {
        case .reviewing(let current), .submitting(let current): review = current
        default: return nil
        }
        return review.rows.contains { $0.skippedUnsupportedRule && isIncluded($0) }
            ? SkippedRuleNotice.message : nil
    }

    var isSubmitting: Bool {
        if case .submitting = state { return true }
        return false
    }

    var isPresenting: Bool {
        switch state {
        case .idle: return false
        case .loading, .configuring, .reviewing, .submitting, .failed: return true
        }
    }

    func load(
        contentsOf url: URL,
        accountID: String,
        budgetID: String,
        repository: any TransactionCSVImportRepositoryProtocol
    ) async {
        guard canStartWorkflow else { return }
        let loadGeneration = generation.begin()
        choices = [:]
        source = nil
        state = .loading
        do {
            let data = try await TransactionCSVImportPipeline.readFile(at: url, maxBytes: maxFileBytes)
            try Task.checkCancellation()
            guard generation.isCurrent(loadGeneration, requiringNotCancelled: false) else { return }
            let request = TransactionCSVImportPreparationRequest(
                budgetID: budgetID, accountID: accountID, data: data, fileName: url.lastPathComponent
            )
            await prepare(request, previous: nil, repository: repository)
        } catch {
            guard generation.isCurrent(loadGeneration, requiringNotCancelled: false) else { return }
            if error.isCancellation { return clearWorkflow() }
            state = .failed(Self.failureMessage(for: error))
        }
    }

    func editSettings() {
        guard case .reviewing(let review) = state, let configuration = review.configuration else { return }
        state = .configuring(TransactionCSVSettingsEditor(configuration: configuration), previous: review)
    }

    func cancelSettings() {
        guard case .configuring(_, let previous) = state else { return }
        generation.begin()
        if let previous {
            state = .reviewing(previous)
        } else {
            clearWorkflow()
        }
    }

    /// The sheet cancels the previous sample task when file options change.
    func refreshSample() async {
        guard case .configuring(let editor, _) = state, editor.isUpdatingSample,
              let source, let session = source.sessionGeneration else { return }
        let ticket = generation.begin()
        do {
            let sample = try await TransactionCSVImportPipeline.sample(
                from: source.data, settings: editor.settings, generation: session
            )
            guard generation.isCurrent(ticket, requiringNotCancelled: true) else { return }
            editor.updateSample(sample)
        } catch {
            guard generation.isCurrent(ticket, requiringNotCancelled: true) else { return }
            state = .failed(Self.failureMessage(for: error))
        }
    }

    func reviewSettings(repository: any TransactionCSVImportRepositoryProtocol) async {
        guard case .configuring(let editor, let previous) = state, editor.canReview, var request = source else {
            return
        }
        request.settings = editor.settings
        await prepare(request, previous: previous, repository: repository)
    }

    private func prepare(
        _ request: TransactionCSVImportPreparationRequest,
        previous: TransactionCSVImportReview?,
        repository: any TransactionCSVImportRepositoryProtocol
    ) async {
        let ticket = generation.begin()
        state = .loading
        preparation?.cancel()
        let task = Task { try await repository.prepareTransactionCSVImport(request) }
        preparation = task
        defer { if generation.isCurrent(ticket, requiringNotCancelled: false) { preparation = nil } }
        do {
            let review = try await withTaskCancellationHandler {
                try await task.value
            } onCancel: {
                task.cancel()
            }
            try Task.checkCancellation()
            guard generation.isCurrent(ticket, requiringNotCancelled: false) else { return }
            source = request
            source?.sessionGeneration = review.sessionGeneration
            // A parser change can make the same line ID refer to a different transaction.
            if let old = previous?.settings, let new = review.settings,
               old.mergeExisting == new.mergeExisting,
               new.fileOptions.preservesRowIdentity(of: old.fileOptions) {
                // Keep explicit exclusions. A new projection can match a different
                // existing row, so a forced insertion must be confirmed again.
                choices = choices.filter { $0.value == .skip }
            } else {
                choices = [:]
            }
            state = .reviewing(review)
        } catch {
            guard generation.isCurrent(ticket, requiringNotCancelled: false) else { return }
            if error.isCancellation {
                clearWorkflow()
            } else if case TransactionCSVImportError.needsSettings(let configuration) = error {
                source = request
                source?.sessionGeneration = configuration.sessionGeneration
                state = .configuring(TransactionCSVSettingsEditor(configuration: configuration), previous: previous)
            } else {
                source = nil
                state = .failed(Self.failureMessage(for: error))
            }
        }
    }

    func choice(for row: TransactionCSVImportReviewRow) -> Choice {
        let choice = choices[row.id] ?? .automatic
        // A reparse can turn a skipped update into a rule exclusion or a locked match.
        return choice == .skip && !row.outcome.writes ? .automatic : choice
    }

    func choose(_ choice: Choice, for row: TransactionCSVImportReviewRow) {
        guard case .reviewing = state else { return }
        switch choice {
        case .automatic: choices.removeValue(forKey: row.id)
        case .skip where row.outcome.writes: choices[row.id] = .skip
        case .addAsNew where row.separateInsert != nil: choices[row.id] = .addAsNew
        default: return
        }
    }

    func toggleIncluded(_ row: TransactionCSVImportReviewRow) {
        guard row.outcome.writes else { return }
        choose(isIncluded(row) ? .skip : .automatic, for: row)
    }

    func isIncluded(_ row: TransactionCSVImportReviewRow) -> Bool {
        row.resolved(for: choice(for: row)) != nil
    }

    var summary: (insert: Int, update: Int, ignored: Int, skipped: Int, byRule: Int, deleted: Int, excluded: Int)? {
        guard case .reviewing(let review) = state else { return nil }
        var summary = (insert: 0, update: 0, ignored: 0, skipped: 0, byRule: 0, deleted: 0, excluded: 0)
        for row in review.rows {
            switch choice(for: row) {
            case .skip:
                summary.excluded += 1
                continue
            case .addAsNew:
                summary.insert += 1
                continue
            case .automatic: break
            }
            switch row.outcome.kind {
            case .insert: summary.insert += 1
            case .update: summary.update += 1
            case .unchanged: summary.ignored += 1
            case .reconciled: summary.skipped += 1
            case .skippedDeleted: summary.deleted += 1
            case .skippedByRule: summary.byRule += 1
            }
        }
        return summary
    }

    struct SummaryLine: Equatable, Identifiable {
        let title: String
        let count: Int
        let symbol: String
        var id: String { title }
    }

    /// Review summary rows in display order. Duplicates and rows that match a
    /// reconciled transaction are different outcomes, so they stay separate.
    var summaryLines: [SummaryLine] {
        guard let summary else { return [] }
        var lines = [
            SummaryLine(title: "New transactions", count: summary.insert, symbol: "plus.square"),
            SummaryLine(title: "Existing transactions updated", count: summary.update, symbol: "pencil.line"),
            SummaryLine(title: "Duplicates left unchanged", count: summary.ignored, symbol: "checkmark.circle")
        ]
        if summary.skipped > 0 {
            lines.append(SummaryLine(title: "Matches reconciled transactions", count: summary.skipped, symbol: "lock.circle"))
        }
        if summary.deleted > 0 {
            lines.append(SummaryLine(title: "Previously deleted", count: summary.deleted, symbol: "trash"))
        }
        if summary.byRule > 0 {
            lines.append(SummaryLine(title: "Skipped by a rule", count: summary.byRule, symbol: "minus.circle"))
        }
        if summary.excluded > 0 {
            lines.append(SummaryLine(title: "Skipped", count: summary.excluded, symbol: "minus.circle"))
        }
        return lines
    }

    var canSubmit: Bool {
        guard case .reviewing(let review) = state else { return false }
        return review.rows.contains { isIncluded($0) }
    }

    var submitTitle: String {
        guard case .reviewing(let review) = state else { return "Import" }
        let count = review.rows.filter { isIncluded($0) }.count
        return "Import \(CountedNoun.text(count, "Transaction"))"
    }

    func submit(repository: any TransactionCSVImportRepositoryProtocol) async {
        guard case .reviewing(let review) = state, canSubmit,
              let source else {
            return
        }
        let submitGeneration = generation.begin()
        let selections = review.rows.compactMap { $0.resolved(for: choice(for: $0)) }
        state = .submitting(review)
        do {
            let result = try await repository.applyTransactionCSVImport(
                TransactionCSVImportApplyRequest(
                    budgetID: source.budgetID,
                    accountID: source.accountID,
                    sessionGeneration: review.sessionGeneration,
                    rows: selections,
                    settings: review.settings
                )
            )
            guard generation.isCurrent(submitGeneration, requiringNotCancelled: false) else { return }
            if result.insertedCount + result.updatedCount > 0 { importFeedback &+= 1 }
            clearWorkflow()
        } catch {
            guard generation.isCurrent(submitGeneration, requiringNotCancelled: false) else { return }
            if error.isCancellation { return clearWorkflow() }
            state = .failed(Self.failureMessage(for: error))
        }
    }

    func reset() {
        guard !isSubmitting else { return }
        clearWorkflow()
    }

    private func clearWorkflow() {
        generation.begin()
        state = .idle
        choices = [:]
        preparation?.cancel()
        preparation = nil
        source = nil
    }

    private var canStartWorkflow: Bool {
        switch state {
        case .idle, .failed: return true
        case .loading, .configuring, .reviewing, .submitting: return false
        }
    }

    private static func failureMessage(for error: Error) -> String {
        if let importError = error as? TransactionCSVImportError {
            if case .invalidRow(let line, .missingDate) = importError {
                return "Transaction \(line) is missing its posting date. Nothing was imported."
            }
            var message = importError.message
            if case .invalidRow = importError {
                message += " Nothing was imported."
            }
            return message
        }
        return "The file could not be imported. Your budget has not been changed."
    }
}
