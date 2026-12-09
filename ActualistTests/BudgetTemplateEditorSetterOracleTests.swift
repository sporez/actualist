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

        #expect(mismatches.isEmpty, Comment(rawValue: OracleComparison.report(caseID, mismatches)))
    }
}
