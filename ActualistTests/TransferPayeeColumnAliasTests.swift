import Foundation
import GRDB
import Testing
@testable import Actualist

/// What each reader and writer of a payee's transfer account sees when the
/// `payees` table names that column differently. Actual's schema has only
/// `transfer_acct`; `transferAccount` and `transfer_account` are aliases
/// Actualist accepts with no observed Actual source. One fixture payee,
/// `xfer-savings` (no name), stands for the account `savings`.
@MainActor
struct TransferPayeeColumnAliasTests {
    enum Variant: String, CaseIterable, CustomTestStringConvertible {
        case transferAcct = "transfer_acct"
        case transferAccount
        case transferAccountSnake = "transfer_account"

        var testDescription: String { rawValue }

        var fixtureSQL: String {
            self == .transferAcct ? "" : "ALTER TABLE payees RENAME COLUMN transfer_acct TO \(rawValue);"
        }
    }

    /// One observation per kind of site.
    struct Resolution: Equatable {
        /// `PayeeSQL.fetchPayees`: the payee read the feed, editor and rules use.
        var read: String?
        /// `TransferSQL.transferAccountID(ifPayee:)`: the write path's transfer lookup.
        var write: String?
        /// `PayeeSQL.reviewPayeeNames`: a nameless transfer payee reads as its account.
        var reviewName: String?
        /// `PayeeManagementSQL.fetchPayeeManagementSnapshot`: the Payees list.
        var payeeList: String?
        /// `AccountSQL.createAccountMessages`: the column a new account's transfer payee is written to.
        var createdColumn: String?
    }

    @Test(arguments: Variant.allCases)
    func everySiteResolvesTheTransferColumn(variant: Variant) async throws {
        let bundle = try await LocalFirstActualStoreTests().makeOpenedWritableStoreBundle(
            additionalFixtureSQL: variant.fixtureSQL
        )
        let database = try #require(bundle.store.database)

        let read = try await PayeeSQL.fetchPayees(in: database)
            .first { $0.id == "xfer-savings" }?.transferAccount
        let write = try await TransferSQL.transferAccountID(ifPayee: "xfer-savings", in: database)
        let reviewNames = try await Self.reviewNames(["xfer-savings"], in: database)
        let payeeList = try await PayeeManagementSQL.fetchPayeeManagementSnapshot(in: database)
            .payees.first { $0.id == "xfer-savings" }?.transferAccountID
        var builder = LocalFirstSyncMessageBuilder()
        let created = try await AccountSQL.createAccountMessages(
            accountID: "new-account",
            name: "New Account",
            offbudget: false,
            builder: &builder,
            in: database
        )
        let createdColumn = created.first {
            $0.dataset == "payees" && $0.serializedValue == "S:new-account"
        }?.column

        let observed = Resolution(
            read: read,
            write: write,
            reviewName: reviewNames["xfer-savings"],
            payeeList: payeeList,
            createdColumn: createdColumn
        )
        #expect(observed == expected(for: variant))
    }

    private static func reviewNames(
        _ payeeIDs: [String],
        in database: isolated BudgetDatabase
    ) throws -> [String: String] {
        try database.queue.read { db in try PayeeSQL.reviewPayeeNames(payeeIDs: payeeIDs, in: database, db: db) }
    }

    /// Today's resolution per variant: `transfer_acct` everywhere, then
    /// `transferAccount` only on the write side and `transfer_account` only in
    /// review names.
    private func expected(for variant: Variant) -> Resolution {
        switch variant {
        case .transferAcct:
            Resolution(read: "savings", write: "savings", reviewName: "Savings", payeeList: "savings",
                       createdColumn: "transfer_acct")
        case .transferAccount:
            Resolution(read: nil, write: "savings", reviewName: nil, payeeList: nil,
                       createdColumn: "transferAccount")
        case .transferAccountSnake:
            Resolution(read: nil, write: nil, reviewName: "Savings", payeeList: nil,
                       createdColumn: nil)
        }
    }
}
