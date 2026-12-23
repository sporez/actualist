import SwiftUI

struct SpendingTransactionsView: View {
    @Environment(SpendingVisit.self) private var visit

    var body: some View {
        NavigationStack {
            AccountTransactionsView(scope: .spending, spendingVisit: visit)
                .id(ObjectIdentifier(visit))
        }
    }
}
