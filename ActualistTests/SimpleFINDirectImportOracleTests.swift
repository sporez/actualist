import Foundation
import Testing
@testable import Actualist

/// The direct SimpleFIN path from raw bridge answer to import, against Actual's whole chain. Each
/// BankSync case that names a simplefin-server scenario recorded what Actual imported from the sync
/// server's answer (raw bridge answer → app-simplefin.js → simpleFinBatchSync). Here the same raw
/// bridge answer goes through the production `SimpleFINBridgeClient`, then the same preparation,
/// rules, matching and writes the server path uses, and the result is compared with Actual's.
/// Candidates are compared in any order; the direct client's row order is compared on its download
/// by `SimpleFINServerOracleReplayTests`.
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
        let mapping = take(Self.mappingKeyCases) { _ in true }
        let notes = take(Self.notesCases) { $0.path.hasSuffix(".notes") && $0.expected != "missing" && $0.actual != "missing" }
        let booked = take(Self.bookedCases) { $0.path.hasSuffix(".cleared") }
        let payee = take(Self.payeeCases) { _ in true }
        let errlist = take(Self.errlistCases) { _ in true }
        let pendingArray = take(Self.pendingArrayCases) { _ in true }
        let duplicates = take(Self.duplicateIDCases) { _ in true }
        let edgeValues = take(Self.edgeValueCases) { _ in true }
        let openingBalance = take(Self.openingBalanceCases) { _ in true }
        let zeroDecimal = take(Self.zeroDecimalCases) { _ in true }
        let trimmedPayee = take(Self.trimmedPayeeCases) { _ in true }

        #expect(remaining.isEmpty, Comment(rawValue: OracleComparison.report(caseID, remaining)))
        if let booked {
            withKnownIssue("OP-131: a direct SimpleFIN row without a pending key is pending, where Actual's server books it") {
                #expect(booked.isEmpty, Comment(rawValue: OracleComparison.report(caseID, booked)))
            }
        }
        if let notes {
            withKnownIssue("OP-132: direct SimpleFIN notes come from extra.notes, where Actual's server uses the description") {
                #expect(notes.isEmpty, Comment(rawValue: OracleComparison.report(caseID, notes)))
            }
        }
        if let payee {
            withKnownIssue("OP-133: a direct SimpleFIN payee falls back to extra.payee and the description, where Actual's server takes payee alone") {
                #expect(payee.isEmpty, Comment(rawValue: OracleComparison.report(caseID, payee)))
            }
        }
        if let errlist {
            withKnownIssue("OP-134: a direct SimpleFIN errlist entry fails the account, where Actual's server ignores errlist") {
                #expect(errlist.isEmpty, Comment(rawValue: OracleComparison.report(caseID, errlist)))
            }
        }
        if let pendingArray {
            withKnownIssue("OP-135: direct SimpleFIN imports rows from a separate pending array, where Actual's server reads only transactions") {
                #expect(pendingArray.isEmpty, Comment(rawValue: OracleComparison.report(caseID, pendingArray)))
            }
        }
        if let duplicates {
            withKnownIssue("OP-136: direct SimpleFIN keeps the first of two rows with one id, where Actual's server keeps both") {
                #expect(duplicates.isEmpty, Comment(rawValue: OracleComparison.report(caseID, duplicates)))
            }
        }
        if let edgeValues {
            withKnownIssue("OP-143: direct SimpleFIN reads pending and posted edge values otherwise than Actual's server") {
                #expect(edgeValues.isEmpty, Comment(rawValue: OracleComparison.report(caseID, edgeValues)))
            }
        }
        if let openingBalance {
            withKnownIssue("OP-140: a first SimpleFIN sync opens at the decimal bank balance, where the oracle opens at the server's startingBalance") {
                #expect(openingBalance.isEmpty, Comment(rawValue: OracleComparison.report(caseID, openingBalance)))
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
        if let mapping {
            withKnownIssue("OP-147: a custom field mapping naming a sync-server key falls back on the direct path, where the oracle reads that key") {
                #expect(mapping.isEmpty, Comment(rawValue: OracleComparison.report(caseID, mapping)))
            }
        }
    }

    // The cases each registered difference affects (config/parity/known-divergences.json).
    private static let notesCases: Set<String> = [
        "sfs-booked-and-pending", "sfs-duplicate-ids-first-import", "sfs-extra-fields", "sfs-first-sync-bal-empty",
        "sfs-first-sync-bal-integer", "sfs-first-sync-bal-negative", "sfs-first-sync-bal-one-decimal",
        "sfs-first-sync-bal-thousands", "sfs-jpy-account-jpy-budget", "sfs-multi-account-start-dates",
        "sfs-non-usd-account-eur-budget", "sfs-non-usd-account", "sfs-payee-with-spaces", "sfs-pending-edge-values",
        "sfs-pending-key-absent", "sfs-row-order", "sfs-separate-pending-array", "sfs-server-download-fields",
        "sfs-start-date-filter", "sfs-range-warnings-demo-shape",
    ]
    private static let bookedCases: Set<String> = ["sfs-pending-key-absent", "sfs-range-warnings-demo-shape"]
    private static let payeeCases: Set<String> = ["sfs-extra-fields"]
    private static let errlistCases: Set<String> = ["sfs-errlist-entry"]
    private static let pendingArrayCases: Set<String> = ["sfs-separate-pending-array"]
    private static let duplicateIDCases: Set<String> = ["sfs-duplicate-ids-existing-row", "sfs-duplicate-ids-first-import"]
    private static let edgeValueCases: Set<String> = ["sfs-pending-edge-values"]
    private static let openingBalanceCases: Set<String> = [
        "sfs-first-sync-bal-integer", "sfs-first-sync-bal-one-decimal", "sfs-first-sync-bal-thousands", "sfs-first-sync-bal-empty",
    ]
    private static let zeroDecimalCases: Set<String> = ["sfs-jpy-account-jpy-budget"]
    private static let trimmedPayeeCases: Set<String> = ["sfs-payee-with-spaces"]
    private static let mappingKeyCases: Set<String> = ["sfs-server-download-fields-custom-mapping"]
}
