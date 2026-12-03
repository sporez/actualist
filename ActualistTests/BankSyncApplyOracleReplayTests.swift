import Foundation
import Testing
@testable import Actualist

/// The production Bank Sync apply path against Actual's Sync All handler, for every BankSync case that
/// downloads a recorded SimpleFIN server answer: the reviewed run (download, then apply each plan) and
/// the background run. Rows, payees and the account's sync cells must match what Actual's
/// `simplefin-batch-sync` handler left. Sources: `scripts/bank-sync-parity/README.md`.
@MainActor
struct BankSyncApplyOracleReplayTests {
    @Test(arguments: BankSyncOracleCaseIDs.simpleFINServer)
    func appliesTheReviewedRun(caseID: String) async throws {
        try await compare(caseID, path: .review)
    }

    @Test(arguments: BankSyncOracleCaseIDs.simpleFINServer)
    func appliesTheBackgroundRun(caseID: String) async throws {
        try await compare(caseID, path: .background)
    }

    private func compare(_ caseID: String, path: BankSyncApplyOracleReplay.Path) async throws {
        let fixture = try BankSyncOracleFixture.load()
        let (expected, actual) = try await BankSyncApplyOracleReplay.replay(try fixture.entry(caseID), fixture: fixture, path: path)
        var comparison = OracleComparison()
        comparison.compare(expected: expected, actual: actual)

        // Each registered difference takes its own mismatches; whatever is left must match. A listed
        // case always runs its known-issue block, so a difference that stops occurring fails until
        // its marker and registry entry go.
        var remaining = comparison.mismatches
        func take(_ cases: Set<String>, _ belongs: (ReplayMismatch) -> Bool) -> [ReplayMismatch]? {
            guard cases.contains(caseID) else { return nil }
            let known = remaining.filter(belongs)
            remaining.removeAll(where: belongs)
            return known
        }
        let firstSyncBalance = take(Self.firstSyncBalanceCases) { $0.path == "account.balance_current" }
        let openingBalance = take(Self.openingBalanceCases) { _ in true }
        let foreignOpening = take(Self.foreignFirstSyncCases) { _ in true }
        let foreignBalance = take(Self.foreignResyncCases) { $0.path == "account.balance_current" }
        let zeroDecimal = take(Self.zeroDecimalCases) { _ in true }
        let trimmedPayee = take(Self.trimmedPayeeCases) { _ in true }
        let failedImportPayees = take(Self.failedImportCases) { $0.path.hasPrefix("payees") }

        #expect(remaining.isEmpty, Comment(rawValue: OracleComparison.report(caseID, remaining)))
        if let firstSyncBalance {
            withKnownIssue("OP-148: a first SimpleFIN sync stores the bank balance, where the oracle stores none until the next sync") {
                #expect(firstSyncBalance.isEmpty, Comment(rawValue: OracleComparison.report(caseID, firstSyncBalance)))
            }
        }
        if let openingBalance {
            withKnownIssue("OP-140: a first SimpleFIN sync opens at the decimal bank balance, where the oracle opens at the server's startingBalance") {
                #expect(openingBalance.isEmpty, Comment(rawValue: OracleComparison.report(caseID, openingBalance)))
            }
        }
        if let foreignOpening {
            withKnownIssue("OP-236: a bank balance in another currency than the budget's is cleared, so a first sync writes no Starting Balance, where the oracle writes it") {
                #expect(foreignOpening.isEmpty, Comment(rawValue: OracleComparison.report(caseID, foreignOpening)))
            }
        }
        if let foreignBalance {
            withKnownIssue("OP-236: a bank balance in another currency than the budget's is cleared, where the oracle stores it") {
                #expect(foreignBalance.isEmpty, Comment(rawValue: OracleComparison.report(caseID, foreignBalance)))
            }
        }
        if let zeroDecimal {
            withKnownIssue("OP-146: a bank amount in a zero-decimal budget is stored in whole units, where the oracle stores it times 100") {
                #expect(zeroDecimal.isEmpty, Comment(rawValue: OracleComparison.report(caseID, zeroDecimal)))
            }
        }
        if let trimmedPayee {
            withKnownIssue("OP-66: a padded provider payee name is created trimmed, where the oracle keeps the spaces") {
                #expect(trimmedPayee.isEmpty, Comment(rawValue: OracleComparison.report(caseID, trimmedPayee)))
            }
        }
        if let failedImportPayees {
            withKnownIssue("OP-149: an account whose download cannot be imported gets no new payees, where the oracle keeps the ones it created before failing") {
                #expect(failedImportPayees.isEmpty, Comment(rawValue: OracleComparison.report(caseID, failedImportPayees)))
            }
        }
    }

    // The cases each registered difference affects (config/parity/known-divergences.json).
    private static let firstSyncBalanceCases: Set<String> = [
        "sfs-first-sync-bal-integer", "sfs-first-sync-bal-negative", "sfs-first-sync-bal-one-decimal",
    ]
    private static let openingBalanceCases: Set<String> = [
        "sfs-first-sync-bal-thousands", "sfs-first-sync-bal-empty",
    ]
    private static let foreignFirstSyncCases: Set<String> = ["sfs-foreign-account-usd-budget-first-sync"]
    private static let foreignResyncCases: Set<String> = ["sfs-foreign-account-usd-budget"]
    private static let zeroDecimalCases: Set<String> = ["sfs-jpy-account-jpy-budget"]
    private static let trimmedPayeeCases: Set<String> = ["sfs-payee-with-spaces"]
    private static let failedImportCases: Set<String> = ["sfs-amount-formats"]
}
