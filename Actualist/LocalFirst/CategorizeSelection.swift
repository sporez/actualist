/// The rows one categorize gesture names, checked against the transactions the
/// caller holds, with the History entry the gesture records.
struct CategorizeSelection: Sendable {
    /// In the order the caller selected them.
    let transactionIDs: [String]
    let accountIDs: [String]
    let monthIDs: [String]
    let descriptor: BudgetActionDescriptor

    init(_ transactions: [ActualTransaction], categoryID: String) throws {
        guard !transactions.isEmpty else {
            throw LocalFirstError.invalidLocalWrite("missing transactions")
        }
        var seen = Set<String>()
        var accountIDs = Set<String>()
        var monthIDs = Set<String>()
        var items: [BudgetCategorizeFact] = []
        for transaction in transactions {
            guard let transactionID = transaction.id,
                  !transactionID.isEmpty,
                  seen.insert(transactionID).inserted else {
                throw LocalFirstError.invalidLocalWrite("invalid transaction selection")
            }
            guard let monthID = transaction.date.actualYearMonth else {
                throw LocalFirstError.invalidLocalWrite("invalid transaction date")
            }
            accountIDs.insert(transaction.account)
            monthIDs.insert(monthID)
            items.append(BudgetCategorizeFact(
                transactionID: transactionID,
                beforeCategoryID: transaction.category,
                afterCategoryID: categoryID
            ))
        }
        transactionIDs = items.map(\.transactionID)
        self.accountIDs = accountIDs.sorted()
        self.monthIDs = monthIDs.sorted()
        descriptor = .categorize(CategorizeTransactionDescriptor(
            month: self.monthIDs.first ?? "",
            categoryID: categoryID,
            items: items
        ))
    }
}
