import Foundation
import Testing
@testable import Actualist

/// Replays the rule editor contract (Actual's `RuleEditor`, `shared/rules.ts` and rule handlers) through the
/// production rule store and `RuleEditorDraftState`.
@MainActor
struct RuleEditorOracleReplayTests {
    /// Read by the `@Test(arguments:)` macro outside the suite's main-actor isolation. Every contract case
    /// the manifest does not list as oracle-only is replayed; the partition test fails when this is empty.
    nonisolated private static let replayedCaseIDs: [String] = {
        guard let ids = try? RuleEditorOracleReplay.cases().ids,
              let manifest = try? OracleManifest(
                  domain: RuleEditorOracleReplay.domain,
                  manifestName: RuleEditorOracleReplay.manifestName,
                  fileName: RuleEditorOracleReplay.fileName
              ) else { return [] }
        return ids.subtracting(manifest.oracleOnly.keys).sorted()
    }()

    @Test
    func manifestPartitionsEveryContractCase() throws {
        let cases = try RuleEditorOracleReplay.cases()
        let manifest = try OracleManifest(
            domain: RuleEditorOracleReplay.domain,
            manifestName: RuleEditorOracleReplay.manifestName,
            fileName: RuleEditorOracleReplay.fileName
        )
        #expect(!Self.replayedCaseIDs.isEmpty)
        let problems = manifest.partitionProblems(fixtureIDs: cases.ids, replayed: Self.replayedCaseIDs)
        #expect(problems.isEmpty, Comment(rawValue: problems.joined(separator: "\n")))
    }

    @Test(arguments: replayedCaseIDs)
    func replaysRuleEditorCase(caseID: String) async throws {
        let cases = try RuleEditorOracleReplay.cases()
        let entry = try cases.entry(caseID)
        var comparison = OracleComparison()
        comparison.compare(
            expected: try RuleEditorOracleReplay.expected(entry),
            actual: try await RuleEditorOracleReplay.replay(entry)
        )

        // Each registered difference takes its own mismatches; whatever is left must match. A listed
        // case always runs its known-issue block, so a difference that stops occurring fails until
        // its marker and registry entry go.
        var remaining = comparison.mismatches
        func take(_ cases: Set<String>, _ patterns: [String]) -> [ReplayMismatch]? {
            guard cases.contains(caseID) else { return nil }
            let divergence = OracleKnownDivergence(op: caseID, patterns: patterns)
            let known = remaining.filter { divergence.covers($0.path) }
            remaining.removeAll { divergence.covers($0.path) }
            return known
        }

        let unsupportedAction = take(Self.unsupportedActionCases, [#"^(editable|states|unavailable|saves)$"#])
        let strictShape = take(Self.strictShapeCases, [#"^(editable|states|unavailable|saves)$"#])
        let amountText = take(["action-set-amount-text"], [#"^(editable|states|unavailable|saves)$"#])
        let blankAmount = take(Self.blankAmountCases, [#"^saves\[\d+\]\.(blocked|stored)$"#])

        #expect(remaining.isEmpty, Comment(rawValue: OracleComparison.report(caseID, remaining)))
        if let unsupportedAction {
            withKnownIssue("OP-209: a rule with a formula or template set, payee name or transfer action, a skipped split number or a missing or unknown split method opens view-only, where Actual edits it") {
                #expect(unsupportedAction.isEmpty, Comment(rawValue: OracleComparison.report(caseID, unsupportedAction)))
            }
        }
        if let strictShape {
            withKnownIssue("OP-210: a stored rule with an empty side, an unknown key, stage or match mode, or a value of the wrong type opens view-only, where Actual edits it") {
                #expect(strictShape.isEmpty, Comment(rawValue: OracleComparison.report(caseID, strictShape)))
            }
        }
        if let amountText {
            withKnownIssue("OP-211: an amount stored as numeric text remains visible and read-only instead of editing it as an amount") {
                #expect(amountText.isEmpty, Comment(rawValue: OracleComparison.report(caseID, amountText)))
            }
        }
        if let blankAmount {
            withKnownIssue("OP-219: changing a set action to amount blocks Save until an amount is entered, where Actual saves a null amount") {
                #expect(blankAmount.isEmpty, Comment(rawValue: OracleComparison.report(caseID, blankAmount)))
            }
        }
    }

    // The cases each registered difference affects (config/parity/known-divergences.json).
    private static let unsupportedActionCases: Set<String> = [
        "action-set-formula", "action-set-payee-name", "action-set-template", "action-set-transfer-field",
        "action-split-no-method", "action-split-remainder", "action-split-unknown-method"
    ]
    private static let strictShapeCases: Set<String> = [
        "action-append-number", "action-set-amount-null", "action-set-cleared-text", "action-set-number-for-id",
        "rule-join-unknown", "rule-stage-unknown", "stored-empty-actions",
        "stored-empty-both", "stored-empty-conditions", "stored-extra-key", "stored-id-is-array", "stored-id-number",
        "stored-id-oneof-mixed", "stored-id-oneof-null-item", "stored-op-wrong-for-id",
        "stored-options-both-directions", "stored-options-non-boolean", "stored-options-on-id",
        "stored-options-unknown"
    ]
    private static let blankAmountCases: Set<String> = [
        "action-field-category-to-amount", "action-field-notes-to-amount"
    ]
}
