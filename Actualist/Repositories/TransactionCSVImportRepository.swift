import Foundation

struct TransactionCSVImportPreparationRequest: Sendable {
    let budgetID: String
    let accountID: String
    let data: Data
    /// The picked file's name. A `.tsv` name defaults the separator to tab,
    /// as Actual's import does.
    var fileName = "import.csv"
    /// `nil` starts from the account's settings saved in Actual (its synced
    /// preferences), as Actual's import does.
    var settings: ImportSettings?
    /// A reparse must still belong to the original opening.
    var sessionGeneration: Int?
}

/// The first source row stays in memory for column selection. Only the
/// resolved settings travel with the final import.
struct TransactionCSVConfiguration: Equatable, Sendable {
    let settings: ImportSettings
    let sample: ImportSourceRow?
    let problem: String?
    var excessTransactionCount: Int? = nil
    let sessionGeneration: Int
}

/// One parsed row with the outcome the shared import reconcile decided for it
/// (the same rules and matching Bank Sync uses).
struct TransactionCSVImportReviewRow: Identifiable, Equatable, Sendable {
    // Reviews can hold 2,500 rows. Box payloads so an absent alternative
    // does not reserve space for another full matched update on every row.
    indirect enum Outcome: Equatable, Sendable {
        /// Unmatched; inserted. The candidate is the row after rules, and
        /// `isTransfer` is true when it resolved to a transfer payee, the only
        /// way a CSV row becomes a transfer.
        case insert(BankSyncReconciliation.Candidate, isTransfer: Bool)
        /// Matched; the update fills the stored row, and `existing` is the
        /// stored row as reviewed, which apply re-checks inside the commit.
        case update(BankSyncReconciliation.MatchedUpdate, existing: BankSyncReconciliation.Existing)
        /// Matched, and nothing would change (a duplicate).
        case unchanged
        /// Matched a reconciled row; it is locked, so nothing is written.
        case reconciled
        /// The account excludes previously deleted statement IDs.
        case skippedDeleted
        /// A delete-transaction rule drops the row.
        case skippedByRule

        enum Kind: Equatable, Sendable {
            case insert, update, unchanged, reconciled, skippedDeleted, skippedByRule
        }

        var kind: Kind {
            switch self {
            case .insert: .insert
            case .update: .update
            case .unchanged: .unchanged
            case .reconciled: .reconciled
            case .skippedDeleted: .skippedDeleted
            case .skippedByRule: .skippedByRule
            }
        }

        /// Only inserts and updates write anything.
        var writes: Bool {
            switch self {
            case .insert, .update: true
            case .unchanged, .reconciled, .skippedDeleted, .skippedByRule: false
            }
        }
    }

    enum Choice: Hashable, Sendable {
        case automatic, addAsNew, skip
    }

    let row: TransactionCSVImportRow
    let outcome: Outcome
    var skippedUnsupportedRule = false
    var unchangedMatch: BankSyncReconciliation.Existing?

    /// A separate insert uses the same rule projection as the original match.
    var separateInsert: Outcome?
    /// Live local rows carrying this statement ID when it was reviewed.
    var importedIDOwners: Set<String> = []

    var id: String { row.id }

    func resolved(for choice: Choice) -> Self? {
        switch choice {
        case .automatic: return outcome.writes ? self : nil
        case .skip: return nil
        case .addAsNew:
            guard let separateInsert, case .insert = separateInsert else { return nil }
            return Self(
                row: row, outcome: separateInsert, skippedUnsupportedRule: skippedUnsupportedRule,
                importedIDOwners: importedIDOwners
            )
        }
    }
}

struct TransactionCSVImportReview: Equatable, Sendable {
    let rows: [TransactionCSVImportReviewRow]
    /// Store session the review was matched against. Apply rejects a review
    /// from an earlier session.
    let sessionGeneration: Int
    var configuration: TransactionCSVConfiguration?
    var settings: ImportSettings? { configuration?.settings }

    var payeeNames: [String: String] = [:]
    var categoryNames: [String: String] = [:]
    var sameSideTransfers: Set<String> = []

    struct Values {
        let dateText: String
        let amountMinorUnits: Int
        let payeeName: String?
        let categoryName: String?
        let notes: String?
    }

    /// A match keeps the stored amount and generally its date. Add as New
    /// instead uses the projected insert, even for a locked match.
    func values(for item: TransactionCSVImportReviewRow, choice: TransactionCSVImportReviewRow.Choice) -> Values {
        func values(_ day: String, _ amount: Int, _ payee: String?, _ name: String?,
                    _ category: String?, _ notes: String?, creatingTransfer: Bool) -> Values {
            let clearsCategory = creatingTransfer && payee.map(sameSideTransfers.contains) == true
            return Values(
                dateText: Int(day).map(PackedDate.iso) ?? item.row.dateText,
                amountMinorUnits: amount,
                payeeName: payee.flatMap { payeeNames[$0] } ?? name,
                categoryName: clearsCategory ? nil : category.flatMap { categoryNames[$0] },
                notes: notes
            )
        }
        switch item.resolved(for: choice)?.outcome ?? item.outcome {
        case .insert(let candidate, let transfer):
            return values(candidate.dayID, candidate.amountMinorUnits, candidate.payeeID,
                          candidate.payeeID == nil ? candidate.payeeName : nil, candidate.categoryID,
                          candidate.notes, creatingTransfer: transfer && !candidate.isSplit)
        case .update(let update, let existing):
            return values(update.dayID ?? existing.dayID, existing.amountMinorUnits, update.payeeID,
                          update.newPayeeName, update.categoryID, update.notes,
                          creatingTransfer: !existing.isTransfer && !existing.isParent && existing.payeeID != update.payeeID)
        case .unchanged, .reconciled, .skippedByRule, .skippedDeleted:
            if let existing = item.unchangedMatch {
                return values(existing.dayID, existing.amountMinorUnits, existing.payeeID, nil,
                              existing.categoryID, existing.notes, creatingTransfer: false)
            }
            let file = item.row
            return Values(dateText: file.dateText, amountMinorUnits: file.amountMinorUnits,
                          payeeName: file.payeeName, categoryName: file.categoryName, notes: file.notes)
        }
    }
}

/// Already-decided rows for the apply step. Rows the reviewer excluded are
/// simply absent; rows whose outcome writes nothing carry no write.
struct TransactionCSVImportApplyRequest: Sendable {
    let budgetID: String
    let accountID: String
    let sessionGeneration: Int
    let rows: [TransactionCSVImportReviewRow]
    var settings: ImportSettings?
}

struct TransactionCSVImportApplyResult: Equatable, Sendable {
    let insertedCount: Int
    let updatedCount: Int
}

@MainActor
protocol TransactionCSVImportRepositoryProtocol: AnyObject {
    /// Parses and validates the whole file (all-or-nothing), then matches it
    /// against the account's existing rows for review. Writes nothing.
    func prepareTransactionCSVImport(
        _ request: TransactionCSVImportPreparationRequest
    ) async throws -> TransactionCSVImportReview

    /// Applies the decided rows in one local commit; any failure writes zero
    /// rows.
    func applyTransactionCSVImport(
        _ request: TransactionCSVImportApplyRequest
    ) async throws -> TransactionCSVImportApplyResult
}
