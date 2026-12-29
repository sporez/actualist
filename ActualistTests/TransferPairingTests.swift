import Testing
@testable import Actualist

/// Actual's `validForTransfer`, whose own cases these follow. The oracle replays only pairs it links.
struct TransferPairingTests {
    enum Change: CaseIterable {
        case none, zeroAmounts, sameSign, unequal, sameAccount, linked, splitParent, noAmount, third
    }

    @Test(arguments: Change.allCases)
    func onlyTwoUnlinkedOppositeRowsInDifferentAccountsQualify(change: Change) {
        func row(_ account: String, _ amount: Int?, transferID: String? = nil, isParent: Bool = false) -> ActualTransaction {
            ActualTransaction(
                id: "\(account)-\(amount ?? 0)", account: account, date: "2026-12-28", amount: amount,
                payee: "to-other", payeeName: nil, importedPayee: nil, category: nil, notes: nil, cleared: true,
                isParent: isParent, transferID: transferID
            )
        }
        let withdrawal = row("checking", -500)
        let rows: [ActualTransaction] = switch change {
        case .none: [withdrawal, row("card", 500)]
        case .zeroAmounts: [row("checking", 0), row("card", 0)]
        case .sameSign: [withdrawal, row("card", -500)]
        case .unequal: [withdrawal, row("card", 501)]
        case .sameAccount: [withdrawal, row("checking", 500)]
        case .linked: [withdrawal, row("card", 500, transferID: "elsewhere")]
        case .splitParent: [withdrawal, row("card", 500, isParent: true)]
        case .noAmount: [withdrawal, row("card", nil)]
        case .third: [withdrawal, row("card", 500), row("savings", 500)]
        }
        #expect(TransferPairing.canLink(rows) == [.none, .zeroAmounts].contains(change))
    }
}
