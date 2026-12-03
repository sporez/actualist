import Foundation
import Testing
@testable import Actualist

@Suite("Template editor setters Actual oracle")
struct BudgetTemplateEditorSetterOracleTests {
    /// Read by the `@Test(arguments:)` macro outside the suite's isolation. The partition test fails
    /// when this is empty or leaves a fixture case unaccounted for.
    nonisolated private static let replayedCaseIDs: [String] =
        ((try? BudgetTemplateEditorSetterReplay.fixture())?.setters ?? []).filter { $0.scope == "replay" }.map(\.id)

    @Test func everySetterCaseIsReplayedOrOracleOnlyWithAReason() throws {
        let fixture = try BudgetTemplateEditorSetterReplay.fixture()
        let now = try BudgetTemplateEditorSetterReplay.now(fixture)
        let ids = fixture.setters.map(\.id)
        #expect(Set(ids).count == ids.count)
        #expect(Set(Self.replayedCaseIDs).count == Self.replayedCaseIDs.count)
        for entry in fixture.setters where entry.scope != "replay" {
            #expect(entry.scope == "oracle-only", "\(entry.id) scope")
            #expect(!(entry.reason ?? "").isEmpty, "\(entry.id) reason")
            // Oracle-only means Actualist cannot read the weekly average template on either side.
            let unreadable = [entry.input, entry.expected].contains {
                $0.contains("weeklyAverage") && (try? BudgetTemplateDefinition.normalizedDrafts(fromJSON: $0, now: now)) == nil
            }
            #expect(unreadable, "\(entry.id) is expressible; replay it")
        }
        #expect(Self.replayedCaseIDs.count + fixture.setters.filter { $0.scope == "oracle-only" }.count == ids.count)
    }

    @Test(arguments: replayedCaseIDs)
    func editorSetterMatchesPinnedReducer(caseID: String) throws {
        let fixture = try BudgetTemplateEditorSetterReplay.fixture()
        let entry = try #require(fixture.setters.first { $0.id == caseID })
        let mismatches = try BudgetTemplateEditorSetterReplay.mismatches(entry, now: BudgetTemplateEditorSetterReplay.now(fixture))

        // Each registered difference takes its own mismatches; whatever is left must match. A listed
        // case always runs its known-issue block, so a difference that stops occurring fails until
        // its marker and registry entry go.
        var remaining = mismatches
        func take(_ cases: Set<String>, _ patterns: [String]) -> [ReplayMismatch]? {
            guard cases.contains(caseID) else { return nil }
            let divergence = OracleKnownDivergence(op: caseID, patterns: patterns)
            let known = remaining.filter { divergence.covers($0.path) }
            remaining.removeAll { divergence.covers($0.path) }
            return known
        }
        let counts = take(Self.countCases, [#"^\[0\]\.(period\.amount|repeat|numMonths|lookBack)$"#])
        let zeroLookBack = take(Self.zeroLookBackCases, [#"^\[0\]\.lookBack$"#])
        let weight = take(Self.weightCases, [#"^\[0\]\.weight$"#])
        let priority = take(Self.priorityCases, [#"^\[0\]\.priority$"#])
        let untyped = take(Self.untypedAdjustmentCases, [#"^input$"#])

        #expect(remaining.isEmpty, Comment(rawValue: OracleComparison.report(caseID, remaining)))
        if let counts {
            withKnownIssue("OP-203: a count field entry that is 0, blank, negative or a decimal is refused, where Actual commits it as a whole number of at least 1") {
                #expect(counts.isEmpty, Comment(rawValue: OracleComparison.report(caseID, counts)))
            }
        }
        if let zeroLookBack {
            withKnownIssue("OP-204: a Copy look-back of 0 is accepted, where Actual commits 1") {
                #expect(zeroLookBack.isEmpty, Comment(rawValue: OracleComparison.report(caseID, zeroLookBack)))
            }
        }
        if let weight {
            withKnownIssue("OP-205: a Remainder weight of 0 or a fraction is accepted, where Actual commits a whole number of at least 1") {
                #expect(weight.isEmpty, Comment(rawValue: OracleComparison.report(caseID, weight)))
            }
        }
        if let priority {
            withKnownIssue("OP-206: a priority that is a decimal, negative or above 1000 is refused, where Actual rounds it, floors it at 0 and accepts any size") {
                #expect(priority.isEmpty, Comment(rawValue: OracleComparison.report(caseID, priority)))
            }
        }
        if let untyped {
            withKnownIssue("OP-207: an average with an adjustment but no adjustment type opens view-only, where Actual edits it as a percentage") {
                #expect(untyped.isEmpty, Comment(rawValue: OracleComparison.report(caseID, untyped)))
            }
        }
    }

    // The cases each registered difference affects (config/parity/known-divergences.json).
    private static let countCases: Set<String> = [
        "fixed-period-amount-text-zero", "fixed-period-amount-text-decimal", "fixed-period-amount-text-empty",
        "fixed-period-amount-text-negative", "by-repeat-every-text-zero", "by-repeat-every-text-decimal",
        "copy-periods-text-decimal", "average-periods-text-zero", "average-periods-text-decimal",
    ]
    private static let zeroLookBackCases: Set<String> = ["copy-periods-text-zero"]
    private static let weightCases: Set<String> = [
        "remainder-weight-text-zero", "remainder-weight-text-fraction", "remainder-weight-text-decimal",
    ]
    private static let priorityCases: Set<String> = ["priority-text-decimal", "priority-text-negative", "priority-text-large"]
    private static let untypedAdjustmentCases: Set<String> = ["average-adjustment-untyped-amount"]
}
