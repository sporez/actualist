import GRDB

enum TransferRulePreviewSQL {
    struct Metadata: Sendable {
        let notes: String?
        let cleared: Bool
        let scheduleID: String?
        let skippedUnsupportedRule: Bool
    }

    /// Actual's addTransfer keeps only notes, cleared and schedule from the destination rules.
    /// Both legs use the matched schedule, falling back to the source schedule.
    static func preview(
        source draft: TransactionDraft,
        destinationAccountID: String,
        destinationPayeeID: String,
        in database: isolated BudgetDatabase,
        db: Database
    ) throws -> Metadata {
        let destinationDraft = TransactionDraft(
            accountID: destinationAccountID,
            date: draft.date,
            amountMinorUnits: -draft.amountMinorUnits,
            payeeID: destinationPayeeID,
            payeeName: "",
            categoryID: nil,
            notes: draft.counterpartNotes,
            cleared: false,
            isTransfer: true,
            scheduleID: draft.scheduleID
        )
        let pairedPreview = try RulePreviewSQL.previewRules(for: destinationDraft, in: database, db: db)
        return Metadata(
            notes: pairedPreview.notes,
            cleared: pairedPreview.cleared ?? false,
            scheduleID: pairedPreview.scheduleID ?? draft.scheduleID,
            skippedUnsupportedRule: pairedPreview.skippedUnsupportedRule
        )
    }
}
