import Foundation
import Testing
@testable import Actualist

/// The direct SimpleFIN path from raw bridge answer to import, against Actual's whole chain. Each
/// BankSync case that names a simplefin-server scenario recorded what Actual imported from the sync
/// server's answer (raw bridge answer → app-simplefin.js → simpleFinBatchSync). Here the same raw
/// bridge answer goes through the production `SimpleFINBridgeClient`, then the same preparation,
/// rules, matching and writes the server path uses, and the result is compared with Actual's.
/// The client's download equals the server path's (`SimpleFINServerOracleReplayTests`), so the
/// differences left are the ones the import has on both paths.
@MainActor
struct SimpleFINDirectImportOracleTests {
    @Test(arguments: BankSyncOracleCaseIDs.simpleFINServer)
    func importsThroughTheDirectClient(caseID: String) async throws {
        let fixture = try BankSyncOracleFixture.load()
        let comparison = try await BankSyncOracleReplay.replay(try fixture.entry(caseID), fixture: fixture, simpleFINSource: .direct)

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
        let openingBalance = take(Self.openingBalanceCases) { _ in true }
        let foreignBalance = take(Self.foreignBalanceCases) { _ in true }
        let zeroDecimal = take(Self.zeroDecimalCases) { _ in true }
        let trimmedPayee = take(Self.trimmedPayeeCases) { _ in true }

        #expect(remaining.isEmpty, Comment(rawValue: OracleComparison.report(caseID, remaining)))
        if let openingBalance {
            withKnownIssue("OP-140: a first SimpleFIN sync opens at the decimal bank balance, where the oracle opens at the server's startingBalance") {
                #expect(openingBalance.isEmpty, Comment(rawValue: OracleComparison.report(caseID, openingBalance)))
            }
        }
        if let foreignBalance {
            withKnownIssue("OP-236: a bank balance in another currency than the budget's is cleared, so a first sync writes no Starting Balance, where the oracle writes it") {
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
    }

    // The cases each registered difference affects (config/parity/known-divergences.json).
    private static let openingBalanceCases: Set<String> = [
        "sfs-first-sync-bal-thousands", "sfs-first-sync-bal-empty",
    ]
    private static let foreignBalanceCases: Set<String> = ["sfs-foreign-account-usd-budget-first-sync"]
    private static let zeroDecimalCases: Set<String> = ["sfs-jpy-account-jpy-budget"]
    private static let trimmedPayeeCases: Set<String> = ["sfs-payee-with-spaces"]
}
