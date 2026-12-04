import Foundation
import Testing
@testable import Actualist

/// Bank Sync never reads a currency, as in Actual: a row or balance in any currency, or none,
/// imports in the budget's units.
struct BankSyncForeignCurrencyTests {
    private static let preferences = BankSyncLinkSQL.BankSyncImportPreferences(
        importPending: true,
        importNotes: true,
        customMappingsJSON: nil
    )

    private func download(accountCurrency: String?, rowCurrency: String?) -> BankSyncAccountDownload {
        BankSyncAccountDownload(
            transactions: [
                BankSyncRemoteTransaction(
                    id: "tx-1",
                    dateUnixSeconds: 1_791_028_800,
                    amount: "-19.90",
                    currency: rowCurrency,
                    payeeName: "Cafe",
                    notes: nil,
                    booked: true,
                    accountID: nil
                ),
            ],
            currentBalance: BankSyncDecimalBalance(amount: "100.00", currency: accountCurrency),
            startingBalance: nil,
            errorType: nil,
            errorCode: nil
        )
    }

    @Test(arguments: [
        BankSyncProviderKind.simpleFIN, .enableBanking,
    ], [
        ("EUR", "USD"), ("JPY", "JPY"), ("GBP", "GBP"), (nil, nil),
    ] as [(String?, String?)])
    func rowsAndBalancesImportInAnyCurrency(
        provider: BankSyncProviderKind,
        currencies: (account: String?, row: String?)
    ) throws {
        let download = download(accountCurrency: currencies.account, rowCurrency: currencies.row)
        let prepared = try BankSyncDownloadPreparation.prepare(
            download,
            provider: provider,
            accountID: "savings",
            payeeIDsByName: [:],
            preferences: Self.preferences
        )
        #expect(prepared.problems.isEmpty)
        #expect(prepared.candidates.map(\.amountMinorUnits) == [-1_990])
        #expect(BankSyncBalancePlanning.disposition(download: download, fallbackRemote: nil) == .set(10_000))
    }
}
