import Foundation
import Testing
@testable import Actualist

/// Which currency a SimpleFIN row is checked against the budget's. Actual's sync server labels every
/// row USD whatever the account's currency, so a row imports when the budget accepts either the
/// account's currency (carried with its balance) or the row's label.
struct BankSyncSimpleFINCurrencyTests {
    private static let preferences = BankSyncLinkSQL.BankSyncImportPreferences(
        importPending: true,
        importNotes: true,
        customMappingsJSON: nil
    )

    private func download(accountCurrency: String?, rowCurrency: String? = "USD") -> BankSyncAccountDownload {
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
            currentBalance: accountCurrency.map { BankSyncDecimalBalance(amount: "100.00", currency: $0) },
            startingBalance: nil,
            errorType: nil,
            errorCode: nil
        )
    }

    private func prepare(
        _ download: BankSyncAccountDownload,
        budget: String?,
        provider: BankSyncProviderKind = .simpleFIN
    ) throws -> BankSyncDownloadPreparation.Prepared {
        try BankSyncDownloadPreparation.prepare(
            download,
            provider: provider,
            accountID: "savings",
            currency: budget.map { BudgetCurrency.catalog(code: $0) } ?? .none,
            payeeIDsByName: [:],
            preferences: Self.preferences
        )
    }

    @Test func accountInTheBudgetsCurrencyImportsDespiteTheUSDLabel() throws {
        let prepared = try prepare(download(accountCurrency: "EUR"), budget: "EUR")
        #expect(prepared.problems.isEmpty)
        #expect(prepared.candidates.count == 1)
        #expect(prepared.candidates.first?.amountMinorUnits == -1990)
    }

    @Test func foreignAccountInAUSDBudgetKeepsImportingThroughTheUSDLabel() throws {
        let prepared = try prepare(download(accountCurrency: "EUR"), budget: "USD")
        #expect(prepared.problems.isEmpty)
        #expect(prepared.candidates.count == 1)
    }

    @Test func rowLabelledWithTheAccountsCurrencyImports() throws {
        let prepared = try prepare(download(accountCurrency: "EUR", rowCurrency: "EUR"), budget: "EUR")
        #expect(prepared.problems.isEmpty)
        #expect(prepared.candidates.count == 1)
    }

    @Test func usdAccountInAnotherCurrencysBudgetIsRefused() throws {
        let prepared = try prepare(download(accountCurrency: "USD"), budget: "EUR")
        #expect(prepared.candidates.isEmpty)
        #expect(prepared.problems.map(\.message) == ["Currency mismatch (USD bank transaction, EUR budget)"])
    }

    @Test func accountWithoutACurrencyFallsBackToTheRowLabel() throws {
        let refused = try prepare(download(accountCurrency: nil), budget: "EUR")
        #expect(refused.candidates.isEmpty)
        #expect(refused.problems.map(\.message) == ["Currency mismatch (USD bank transaction, EUR budget)"])

        let accepted = try prepare(download(accountCurrency: nil), budget: "USD")
        #expect(accepted.problems.isEmpty)
        #expect(accepted.candidates.count == 1)
    }

    /// Neither currency fits: the message names the account's, not the server's USD label.
    @Test func refusalNamesTheAccountsCurrency() throws {
        let prepared = try prepare(download(accountCurrency: "EUR"), budget: "JPY")
        #expect(prepared.candidates.isEmpty)
        #expect(prepared.problems.map(\.message) == ["Currency mismatch (EUR bank transaction, JPY budget)"])
    }

    @Test func budgetWithoutACurrencyAcceptsASameScaleAccount() throws {
        let prepared = try prepare(download(accountCurrency: "EUR"), budget: nil)
        #expect(prepared.problems.isEmpty)
        #expect(prepared.candidates.count == 1)
    }

    @Test func aRowWithoutACurrencyLabelIsStillUnreadable() throws {
        let prepared = try prepare(download(accountCurrency: "EUR", rowCurrency: nil), budget: "EUR")
        #expect(prepared.candidates.isEmpty)
        #expect(prepared.problems.map(\.message) == ["Missing transaction currency"])
    }

    /// Enable Banking rows keep the row's own currency check, whatever balance rides along.
    @Test func enableBankingIgnoresTheAccountCurrency() throws {
        let prepared = try prepare(download(accountCurrency: "EUR", rowCurrency: "GBP"), budget: "EUR", provider: .enableBanking)
        #expect(prepared.candidates.isEmpty)
        #expect(prepared.problems.map(\.message) == ["Currency mismatch (GBP bank transaction, EUR budget)"])
    }
}
