import Foundation

enum TransactionStatusFilter: String, CaseIterable, Hashable, Sendable {
    case all
    case uncategorized
    case uncleared
    case cleared
    case reconciled
}

struct YearMonth: Hashable, Sendable, RawRepresentable {
    let rawValue: String

    init(rawValue: String) {
        self.rawValue = rawValue
    }

    init(date: Date) {
        let components = Calendar(identifier: .gregorian).dateComponents([.year, .month], from: date)
        self.rawValue = Self.id(year: components.year ?? 1970, month: components.month ?? 1)
    }
}

struct TransactionDraft: Hashable, Sendable {
    let accountID: String
    let date: Date
    let amountMinorUnits: Int
    let payeeID: String?
    let payeeName: String
    let categoryID: String?
    let notes: String?
    let cleared: Bool
    let isTransfer: Bool
    var importedPayee: String? = nil
    var importedID: String? = nil
    var sortOrder: Double? = nil
    var reconciled = false
    /// A split draft already assembled as a parent carries its own payee.
    /// Otherwise the supplied payee is the pre-split value used to seed children.
    var isParent = false
    var splits: [TransactionSplitDraft] = []
    var scheduleID: String? = nil

    var month: YearMonth {
        YearMonth(date: date)
    }

    /// The notes a new transfer counterpart gets: Actual's `addTransfer` copies `notes || null`,
    /// so an empty note leaves the counterpart without one.
    var counterpartNotes: String? {
        notes.flatMap { $0.isEmpty ? nil : $0 }
    }

    var isSplit: Bool {
        !splits.isEmpty
    }

    func withNotes(_ notes: String?) -> TransactionDraft {
        TransactionDraft(
            accountID: accountID,
            date: date,
            amountMinorUnits: amountMinorUnits,
            payeeID: payeeID,
            payeeName: payeeName,
            categoryID: categoryID,
            notes: notes,
            cleared: cleared,
            isTransfer: isTransfer,
            importedPayee: importedPayee,
            importedID: importedID,
            sortOrder: sortOrder,
            reconciled: reconciled,
            isParent: isParent,
            splits: splits,
            scheduleID: scheduleID
        )
    }

    func withoutBudgetCategory() -> TransactionDraft {
        TransactionDraft(
            accountID: accountID,
            date: date,
            amountMinorUnits: amountMinorUnits,
            payeeID: payeeID,
            payeeName: payeeName,
            categoryID: nil,
            notes: notes,
            cleared: cleared,
            isTransfer: isTransfer,
            importedPayee: importedPayee,
            importedID: importedID,
            sortOrder: sortOrder,
            reconciled: reconciled,
            isParent: isParent,
            splits: splits.map {
                TransactionSplitDraft(
                    id: $0.id,
                    categoryID: nil,
                    categoryName: $0.categoryName,
                    amountMinorUnits: $0.amountMinorUnits,
                    payeeID: $0.payeeID,
                    notes: $0.notes,
                    sortOrder: $0.sortOrder
                )
            },
            scheduleID: scheduleID
        )
    }
}

struct TransactionSplitDraft: Hashable, Sendable, Identifiable {
    let id: String?
    let categoryID: String?
    let categoryName: String?
    let amountMinorUnits: Int
    var payeeID: SplitOptionalField<String> = .omitted
    var notes: SplitOptionalField<String> = .omitted
    var sortOrder: SplitOptionalField<Double> = .omitted
}

struct TransactionMutationResult: Hashable, Sendable {
    let ok: Bool
    let changed: ChangedResources
    /// The write is durable but its local caches were not fully reloaded.
    var refreshPending = false
    var skippedUnsupportedRule = false
}

struct ChangedResources: Hashable, Sendable {
    let accounts: [String]
    let months: [String]
    let transactions: [String]
}

struct TransactionRulePreview: Hashable, Sendable {
    let categoryID: String?
    let notes: String?
    let accountID: String?
    let payeeID: String?
    /// True when the rules left the transaction with no payee (a rule-created split clears the parent's).
    /// `payeeID` nil alone means "unchanged".
    let clearsPayee: Bool
    let amountMinorUnits: Int?
    let date: Date?
    let cleared: Bool?
    let scheduleID: String?
    let deletesTransaction: Bool
    let splits: [TransactionSplitDraft]
    let skippedUnsupportedRule: Bool

    init(
        categoryID: String?,
        notes: String?,
        accountID: String? = nil,
        payeeID: String? = nil,
        clearsPayee: Bool = false,
        amountMinorUnits: Int? = nil,
        date: Date? = nil,
        cleared: Bool? = nil,
        scheduleID: String? = nil,
        deletesTransaction: Bool = false,
        splits: [TransactionSplitDraft] = [],
        skippedUnsupportedRule: Bool = false
    ) {
        self.categoryID = categoryID
        self.notes = notes
        self.accountID = accountID
        self.payeeID = payeeID
        self.clearsPayee = clearsPayee
        self.amountMinorUnits = amountMinorUnits
        self.date = date
        self.cleared = cleared
        self.scheduleID = scheduleID
        self.deletesTransaction = deletesTransaction
        self.splits = splits
        self.skippedUnsupportedRule = skippedUnsupportedRule
    }
}
