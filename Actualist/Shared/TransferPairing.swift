import Foundation

/// Whether two transactions can become the two sides of one transfer: Actual's `validForTransfer`
/// (loot-core `shared/transfer.ts`). Neither is linked, their accounts differ and their amounts
/// cancel out. The dates and payees do not matter, so a transaction that already names the other
/// account but has no link qualifies.
enum TransferPairing {
    struct Side: Equatable, Sendable {
        let accountID: String
        let amountMinorUnits: Int
        let transferID: String?
        let isSplitParent: Bool
    }

    /// A split parent never qualifies. Actual offers it and then writes nothing, because its
    /// query leaves parents out.
    static func canLink(_ first: Side, _ second: Side) -> Bool {
        let (sum, overflow) = first.amountMinorUnits.addingReportingOverflow(second.amountMinorUnits)
        return [first, second].allSatisfy { !$0.isSplitParent && $0.transferID == nil && !$0.accountID.isEmpty }
            && first.accountID != second.accountID
            && !overflow && sum == 0
    }

    /// Whether these are exactly two transactions that can be linked.
    static func canLink(_ transactions: [ActualTransaction]) -> Bool {
        let sides = transactions.compactMap(Side.init)
        return transactions.count == 2 && sides.count == 2 && canLink(sides[0], sides[1])
    }
}

extension TransferPairing.Side {
    /// Nil for a row without an amount.
    init?(_ transaction: ActualTransaction) {
        guard let amount = transaction.amount else { return nil }
        self.init(
            accountID: transaction.account,
            amountMinorUnits: amount,
            transferID: transaction.transferID,
            isSplitParent: transaction.isParent
        )
    }
}
