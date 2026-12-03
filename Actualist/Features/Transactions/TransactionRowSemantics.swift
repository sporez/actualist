import Foundation

/// Lookup tables needed to project a transaction row without owning store state.
struct TransactionRowLookup: Equatable, Sendable {
    var payeeNames: [String: String] = [:]
    var categoryNames: [String: String] = [:]
    var transferPayeeIDs: Set<String> = []
    var transferAccountIDsByPayeeID: [String: String] = [:]
    var offBudgetAccountIDs: Set<String> = []
}

/// Pure Actual row/family presentation. Payee text follows Actual's
/// `useDisplayPayee` and mobile transaction row. Views render this value; they
/// do not recompute payee fallbacks, split identity, or money.
struct TransactionRowSemantics: Equatable, Hashable, Sendable {
    enum PayeeKind: Equatable, Hashable, Sendable {
        case named
        case noPayee
        case unresolved
        case splitNoPayee
    }

    static let noPayeeText = "(No payee)"
    private static let splitNoPayeeText = "Split (no payee)"

    enum Status: Equatable, Hashable, Sendable {
        case uncleared
        case cleared
        case reconciled
    }

    enum TransferDirection: Equatable, Hashable, Sendable {
        case inflow
        case outflow
    }

    let payeeKind: PayeeKind
    let payeeText: String
    let categoryText: String
    let categoryKind: TransactionCategoryKind
    let isParent: Bool
    let isChild: Bool
    let status: Status
    let notes: String?
    let errorDifference: Int?
    /// Remainder after the expense-parent display flip. Positive is left,
    /// negative is over. Nil when there is no visible mismatch.
    let errorDisplayedCents: Int?
    let transferDirection: TransferDirection?
    /// The entity Sample Values names for the payee text: the payee, or the
    /// account of a transfer, which shows an account name.
    fileprivate let payeeSample: SampleIdentity
    /// The category's own ID, or its visible text when the row has none.
    fileprivate let categorySampleID: String

    fileprivate struct SampleIdentity: Equatable, Hashable, Sendable {
        let kind: PrivacyDisplayKind
        let id: String
    }

    var isSplitFamily: Bool { isParent || isChild }
    var isPlaceholderPayee: Bool {
        switch payeeKind {
        case .noPayee, .unresolved, .splitNoPayee:
            true
        case .named:
            false
        }
    }

    static func project(
        _ transaction: ActualTransaction,
        lookup: TransactionRowLookup,
        privacyEnabled: Bool = false
    ) -> TransactionRowSemantics {
        let payee = payeeProjection(for: transaction, lookup: lookup)
        let category = categoryProjection(for: transaction, lookup: lookup)
        let categoryID = nonEmpty(transaction.category) ?? category.text
        let notes = trimmed(transaction.notes)
        let errorDifference = transaction.isParent ? transaction.error?.difference : nil
        let errorDisplayedCents: Int?
        if let errorDifference, errorDifference != 0 {
            errorDisplayedCents = SplitRemainingPresentation.displayedCents(
                remaining: errorDifference,
                parentSignedAmount: transaction.amount ?? 0
            )
        } else {
            errorDisplayedCents = nil
        }
        let semantics = TransactionRowSemantics(
            payeeKind: payee.kind,
            payeeText: payee.text,
            categoryText: category.text,
            categoryKind: category.kind,
            isParent: transaction.isParent,
            isChild: transaction.isChild,
            status: status(for: transaction),
            notes: notes,
            errorDifference: errorDifference,
            errorDisplayedCents: errorDisplayedCents,
            transferDirection: transferDirection(for: transaction, lookup: lookup),
            payeeSample: payee.sample,
            categorySampleID: categoryID
        )
        guard privacyEnabled else {
            return semantics
        }
        return semantics.privatized(transactionID: transaction.rowID)
    }

    private func privatized(transactionID: String) -> TransactionRowSemantics {
        TransactionRowSemantics(
            payeeKind: payeeKind,
            payeeText: isPlaceholderPayee
                ? payeeText
                : PrivacyDisplay.sampleName(for: payeeSample.kind, id: payeeSample.id),
            categoryText: isParent
                ? categoryText
                : PrivacyDisplay.sampleName(for: .category, id: categorySampleID),
            // A sample name reads as a plain category, as it always has.
            categoryKind: isParent ? .split : .named,
            isParent: isParent,
            isChild: isChild,
            status: status,
            // Notes are not an entity, so their sample text keys on the row.
            notes: notes.map { _ in
                PrivacyDisplay.sampleNote(transactionID: transactionID)
            },
            errorDifference: errorDifference,
            errorDisplayedCents: errorDisplayedCents,
            transferDirection: transferDirection,
            payeeSample: payeeSample,
            categorySampleID: categorySampleID
        )
    }

    private static func payeeProjection(
        for transaction: ActualTransaction,
        lookup: TransactionRowLookup
    ) -> (kind: PayeeKind, text: String, sample: SampleIdentity) {
        if transaction.isParent {
            return splitParentPayee(for: transaction, lookup: lookup)
        }
        return ordinaryPayee(for: transaction, lookup: lookup, allowImportedFallback: true)
    }

    private static func splitParentPayee(
        for transaction: ActualTransaction,
        lookup: TransactionRowLookup
    ) -> (kind: PayeeKind, text: String, sample: SampleIdentity) {
        var counts: [String: Int] = [:]
        var mostCommonChild: ActualTransaction?
        var maxCount = 0
        for child in transaction.subtransactions {
            // Actual's query drops the id of a payee it does not list, so such
            // a child counts for nothing.
            guard let payeeID = trimmed(child.payee),
                  child.payeeName != nil || lookup.payeeNames[payeeID] != nil else { continue }
            let next = (counts[payeeID] ?? 0) + 1
            counts[payeeID] = next
            if next > maxCount {
                maxCount = next
                mostCommonChild = child
            }
        }

        guard let mostCommonChild else {
            return (.splitNoPayee, splitNoPayeeText, SampleIdentity(kind: .payee, id: splitNoPayeeText))
        }

        let resolved = ordinaryPayee(
            for: mostCommonChild,
            lookup: lookup,
            allowImportedFallback: false
        )
        let hiddenCount = counts.count - 1
        let text = [
            resolved.kind == .named ? resolved.text : nil,
            hiddenCount > 0 ? "(+\(hiddenCount) more)" : nil
        ]
        .compactMap { $0 }
        .joined(separator: " ")
        return text.isEmpty
            ? (.noPayee, noPayeeText, SampleIdentity(kind: .payee, id: noPayeeText))
            : (.named, text, resolved.sample)
    }

    private static func ordinaryPayee(
        for transaction: ActualTransaction,
        lookup: TransactionRowLookup,
        allowImportedFallback: Bool
    ) -> (kind: PayeeKind, text: String, sample: SampleIdentity) {
        let placeholder = SampleIdentity(kind: .payee, id: noPayeeText)
        if let name = trimmed(transaction.payeeName) {
            return (.named, name, sampleIdentity(forPayee: transaction.payee, text: name, lookup: lookup))
        }
        if let payeeID = trimmed(transaction.payee) {
            guard let name = lookup.payeeNames[payeeID] else { return (.unresolved, noPayeeText, placeholder) }
            // A name of spaces is a name to Actual and shows as blank.
            return name.isEmpty
                ? (.noPayee, noPayeeText, placeholder)
                : (.named, trimmed(name) ?? name, sampleIdentity(forPayee: transaction.payee, text: name, lookup: lookup))
        }
        if allowImportedFallback, let imported = trimmed(transaction.importedPayee) {
            return (.named, imported, SampleIdentity(kind: .payee, id: imported))
        }
        return (.noPayee, noPayeeText, placeholder)
    }

    /// A transfer payee shows its account's name, so Sample Values names the
    /// account. Any other payee keeps its own ID; typed text has none and
    /// stands for itself.
    private static func sampleIdentity(
        forPayee payeeID: String?,
        text: String,
        lookup: TransactionRowLookup
    ) -> SampleIdentity {
        guard let payeeID = nonEmpty(payeeID) else { return SampleIdentity(kind: .payee, id: text) }
        if lookup.transferPayeeIDs.contains(payeeID),
           let accountID = lookup.transferAccountIDsByPayeeID[payeeID] {
            return SampleIdentity(kind: .account, id: accountID)
        }
        return SampleIdentity(kind: .payee, id: payeeID)
    }

    private static func categoryProjection(
        for transaction: ActualTransaction,
        lookup: TransactionRowLookup
    ) -> (kind: TransactionCategoryKind, text: String) {
        func builtIn(_ label: BuiltInCategoryLabel) -> (kind: TransactionCategoryKind, text: String) {
            (.builtIn(label), label.text)
        }
        func named(_ id: String) -> (kind: TransactionCategoryKind, text: String) {
            lookup.categoryNames[id].map { (.named, $0) } ?? builtIn(.uncategorized)
        }
        if lookup.offBudgetAccountIDs.contains(transaction.account) {
            return builtIn(.offBudget)
        }
        if transaction.isParent {
            return (.split, "Split")
        }
        if let payee = transaction.payee, lookup.transferPayeeIDs.contains(payee) {
            if let destinationAccountID = lookup.transferAccountIDsByPayeeID[payee],
               lookup.offBudgetAccountIDs.contains(destinationAccountID) {
                return transaction.category.map(named) ?? builtIn(.uncategorized)
            }
            return builtIn(.accountTransfer)
        }
        return transaction.category.map(named) ?? builtIn(.uncategorized)
    }

    private static func status(for transaction: ActualTransaction) -> Status {
        if transaction.reconciled {
            return .reconciled
        }
        if transaction.cleared?.boolValue == true {
            return .cleared
        }
        return .uncleared
    }

    private static func transferDirection(
        for transaction: ActualTransaction,
        lookup: TransactionRowLookup
    ) -> TransferDirection? {
        guard let payee = transaction.payee, lookup.transferPayeeIDs.contains(payee) else {
            return nil
        }
        return (transaction.amount ?? 0) > 0 ? .inflow : .outflow
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let value, !value.isEmpty else { return nil }
        return value
    }

    private static func trimmed(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
