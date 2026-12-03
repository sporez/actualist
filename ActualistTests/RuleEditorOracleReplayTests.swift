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
        if caseID.hasPrefix("labels-") {
            let expected = try cases.expected(caseID)
            comparison.compare(expected: expected, actual: try RuleEditorOracleReplay.labels(caseID: caseID, expected: expected))
        } else {
            comparison.compare(
                expected: try RuleEditorOracleReplay.expected(entry),
                actual: try await RuleEditorOracleReplay.replay(entry)
            )
        }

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

        let importedReadOnly = take(Self.importedReadOnlyCases, [#"^(editable|states|unavailable|saves)$"#])
        let unsupportedAction = take(Self.unsupportedActionCases, [#"^(editable|states|unavailable|saves)$"#])
        let strictShape = take(Self.strictShapeCases, [#"^(editable|states|unavailable|saves)$"#])
        let lenientNumber = take(Self.lenientNumberCases, [#"^(editable|states|unavailable|saves)$"#])
        let dateDefault = take(Self.dateDefaultCases, [#"^saves\[\d+\]\.(blocked|stored)$"#])
        let dateBetween = take(Self.dateBetweenCases, [
            #"^states\[\d+\]\.conditions\[\d+\]\.ops$"#,
            #"^states\[\d+\]\.conditions\[\d+\]\.op$"#,
            #"^unavailable$"#,
            #"^saves\[\d+\]\.stored\.conditions\[\d+\]\.(op|value)$"#,
            #"^saves\[\d+\]\.(blocked|stored)$"#,
            #"^(editable|states|saves)$"#,
        ])
        let fieldList = take(Self.fieldListCases, [#"^states\[\d+\]\.conditions\[\d+\]\.(field|fieldChoices)$"#])
        let importedName = take(Self.importedNameCases, [#"^saves\[\d+\]\.stored\.conditions\[\d+\]\.field$"#])
        let fieldChangeKeep = take(Self.fieldChangeKeepCases, [
            #"^states\[\d+\]\.conditions\[\d+\]\.op$"#,
            #"^saves\[\d+\]\.stored\.conditions\[\d+\]\.(op|value)$"#,
        ])
        let accountBudgetValue = take(Self.accountBudgetValueCases, [#"^saves\[\d+\]\.stored\.conditions\[\d+\]\.value$"#])
        let actionOperation = take(Self.actionOperationCases, [
            #"^saves\[\d+\]\.stored\.actions\[\d+\]\.(field|options|type|value)$"#,
            #"^states\[\d+\]\.actions\[\d+\]\.field$"#,
            #"^saves\[\d+\]\.(blocked|stored)$"#,
        ])
        let actionField = take(Self.actionFieldCases, [
            #"^saves\[\d+\]\.stored\.actions\[\d+\]\.(options|value)$"#,
            #"^saves\[\d+\]\.(blocked|stored)$"#,
        ])
        let resave = take(Self.resaveCases, [#"^saves\[\d+\]\.stored\.(conditions|actions)\[\d+\]\.(field|type|value)$"#])
        let label = take(Self.labelCases, [#"^(fields|ops|dateOps|actions)\."#])

        #expect(remaining.isEmpty, Comment(rawValue: OracleComparison.report(caseID, remaining)))
        if let importedReadOnly {
            withKnownIssue("OP-208: a rule on the imported payee, which Actual stores as imported_description, opens view-only in Actualist, where Actual edits it") {
                #expect(importedReadOnly.isEmpty, Comment(rawValue: OracleComparison.report(caseID, importedReadOnly)))
            }
        }
        if let unsupportedAction {
            withKnownIssue("OP-209: a rule with a split allocation, link-schedule, formula, template, payee name or transfer action opens view-only, where Actual edits it") {
                #expect(unsupportedAction.isEmpty, Comment(rawValue: OracleComparison.report(caseID, unsupportedAction)))
            }
        }
        if let strictShape {
            withKnownIssue("OP-210: a stored rule with an empty side, an unknown key, stage or match mode, or a value of the wrong type opens view-only, where Actual edits it") {
                #expect(strictShape.isEmpty, Comment(rawValue: OracleComparison.report(caseID, strictShape)))
            }
        }
        if let lenientNumber {
            withKnownIssue("OP-211: Actualist opens and saves a rule with a text, fractional or very large amount, where Actual does not load it or its editor throws") {
                #expect(lenientNumber.isEmpty, Comment(rawValue: OracleComparison.report(caseID, lenientNumber)))
            }
        }
        if let dateDefault {
            withKnownIssue("OP-212: changing a condition to a date field starts with today and can be saved, where Actual starts empty and refuses to save") {
                #expect(dateDefault.isEmpty, Comment(rawValue: OracleComparison.report(caseID, dateDefault)))
            }
        }
        if let dateBetween {
            withKnownIssue("OP-213: a date condition has no is between, and a date holding a range or recurrence opens view-only, where Actual offers and edits both") {
                #expect(dateBetween.isEmpty, Comment(rawValue: OracleComparison.report(caseID, dateBetween)))
            }
        }
        if let fieldList {
            withKnownIssue("OP-214: the field list also offers Payee Name and Reconciled and names a stored payee name, reconciled, transfer or parent condition, where Actual shows a blank field") {
                #expect(fieldList.isEmpty, Comment(rawValue: OracleComparison.report(caseID, fieldList)))
            }
        }
        if let importedName {
            withKnownIssue("OP-215: an imported payee condition chosen in the editor is saved as imported_payee, where Actual saves imported_description") {
                #expect(importedName.isEmpty, Comment(rawValue: OracleComparison.report(caseID, importedName)))
            }
        }
        if let fieldChangeKeep {
            withKnownIssue("OP-216: changing the field of a condition keeps the operator and value only for the same field key, where Actual keeps them for two string or two number fields") {
                #expect(fieldChangeKeep.isEmpty, Comment(rawValue: OracleComparison.report(caseID, fieldChangeKeep)))
            }
        }
        if let accountBudgetValue {
            withKnownIssue("OP-217: changing an account condition to on budget or off budget stores no account, where Actual keeps the old one") {
                #expect(accountBudgetValue.isEmpty, Comment(rawValue: OracleComparison.report(caseID, accountBudgetValue)))
            }
        }
        if let actionOperation {
            withKnownIssue("OP-218: changing the operation of an action resets its field and type, where Actual keeps the old field and type and saves empty options") {
                #expect(actionOperation.isEmpty, Comment(rawValue: OracleComparison.report(caseID, actionOperation)))
            }
        }
        if let actionField {
            withKnownIssue("OP-219: changing the field of a set action saves different defaults than Actual and can save a set account with no account") {
                #expect(actionField.isEmpty, Comment(rawValue: OracleComparison.report(caseID, actionField)))
            }
        }
        if let resave {
            withKnownIssue("OP-220: saving an unchanged rule writes what was stored, where Actual rewrites a missing type, field names, prepend notes and delete actions to its normal form") {
                #expect(resave.isEmpty, Comment(rawValue: OracleComparison.report(caseID, resave)))
            }
        }
        if let label {
            withKnownIssue("OP-221: operator, field and action names are worded differently from Actual (is approximately, is at least, one of, payee name, prepend notes with), with no date wording") {
                #expect(label.isEmpty, Comment(rawValue: OracleComparison.report(caseID, label)))
            }
        }
    }

    // The cases each registered difference affects (config/parity/known-divergences.json).
    private static let importedReadOnlyCases: Set<String> = [
        "field-keep-op-string", "op-imported-is-to-hastags", "op-imported-is-to-oneof",
        "op-imported-oneof-empty-to-is", "op-imported-oneof-to-contains", "ops-imported-payee",
        "stored-string-notoneof-imported", "stored-string-oneof-empty-item"
    ]
    private static let unsupportedActionCases: Set<String> = [
        "action-link-schedule", "action-link-schedule-typed", "action-prepend-with-field", "action-set-formula",
        "action-set-payee-name", "action-set-split-index-one", "action-set-split-index-zero", "action-set-template",
        "action-set-transfer-field", "action-split-fixed-amount", "action-split-fixed-percent",
        "action-split-fixed-percent-text", "action-split-formula", "action-split-no-method",
        "action-split-remainder", "action-split-unknown-method", "action-split-with-fields"
    ]
    private static let strictShapeCases: Set<String> = [
        "action-append-number", "action-set-amount-null", "action-set-cleared-text", "action-set-number-for-id",
        "load-amount-between-inflow", "rule-join-unknown", "rule-stage-unknown", "stored-empty-actions",
        "stored-empty-both", "stored-empty-conditions", "stored-extra-key", "stored-id-is-array", "stored-id-number",
        "stored-id-oneof-mixed", "stored-id-oneof-null-item", "stored-op-isbetween-inflow", "stored-op-wrong-for-id",
        "stored-options-both-directions", "stored-options-non-boolean", "stored-options-on-id",
        "stored-options-unknown", "stored-type-wrong", "stored-type-wrong-amount"
    ]
    private static let lenientNumberCases: Set<String> = [
        "action-set-amount-fraction", "load-amount-between-fraction", "load-amount-between-text",
        "op-amount-text-to-between", "stored-amount-fraction", "stored-amount-large", "stored-amount-text"
    ]
    private static let dateDefaultCases: Set<String> = [
        "field-amount-between-to-date", "field-amount-gt-to-date", "field-cleared-is-to-date",
        "field-date-is-to-date", "field-notes-contains-to-date", "field-payee-is-to-date"
    ]
    private static let dateBetweenCases: Set<String> = [
        "field-amount-between-to-date", "field-amount-gt-to-date", "field-cleared-is-to-date",
        "field-date-is-to-account", "field-date-is-to-amount", "field-date-is-to-amount-inflow",
        "field-date-is-to-amount-outflow", "field-date-is-to-category", "field-date-is-to-category-group",
        "field-date-is-to-cleared", "field-date-is-to-date", "field-date-is-to-imported-payee",
        "field-date-is-to-notes", "field-date-is-to-payee", "field-notes-contains-to-date", "field-payee-is-to-date",
        "load-date-between-reversed", "op-date-between-to-is", "op-date-gt-to-between", "op-date-is-to-between",
        "op-date-is-to-gt", "op-date-is-to-isapprox", "op-date-is-to-oneof", "op-date-month-to-between",
        "op-date-recurring-to-gt", "op-date-recurring-to-isapprox", "op-date-year-to-between", "ops-date",
        "ops-date-recurring", "ops-date-recurring-approx", "stored-date-day", "stored-date-month",
        "stored-date-recurring-weekly", "stored-date-year"
    ]
    private static let fieldListCases: Set<String> = [
        "field-choices", "field-choices-legacy", "field-choices-payee-name", "op-payee-name-is-to-oneof",
        "op-reconciled-is-to-isnot", "ops-parent", "ops-payee-name", "ops-reconciled", "ops-transfer",
        "stored-parent-false", "stored-reconciled-true", "stored-transfer-true"
    ]
    private static let importedNameCases: Set<String> = [
        "field-amount-between-to-imported-payee", "field-amount-gt-to-imported-payee",
        "field-cleared-is-to-imported-payee", "field-date-is-to-imported-payee",
        "field-notes-contains-to-imported-payee", "field-payee-is-to-imported-payee", "field-same-field",
        "stored-field-imported-payee-alias"
    ]
    private static let fieldChangeKeepCases: Set<String> = [
        "field-amount-between-to-amount", "field-amount-gt-to-amount-inflow", "field-amount-gt-to-amount-outflow",
        "field-cleared-is-to-cleared", "field-inflow-to-amount", "field-inflow-to-outflow",
        "field-keep-op-number-inflow", "field-notes-contains-to-imported-payee", "field-payee-is-to-payee"
    ]
    private static let accountBudgetValueCases: Set<String> = [
        "op-account-is-to-offbudget", "op-account-is-to-onbudget", "op-account-oneof-to-onbudget"
    ]
    private static let actionOperationCases: Set<String> = [
        "action-op-append-to-delete-transaction", "action-op-append-to-prepend-notes", "action-op-append-to-set",
        "action-op-delete-to-append-notes", "action-op-delete-to-prepend-notes", "action-op-delete-to-set",
        "action-op-prepend-to-append-notes", "action-op-prepend-to-delete-transaction", "action-op-prepend-to-set",
        "action-op-set-amount-to-append-notes", "action-op-set-amount-to-delete-transaction",
        "action-op-set-amount-to-prepend-notes", "action-op-set-category-to-append-notes",
        "action-op-set-category-to-delete-transaction", "action-op-set-category-to-prepend-notes",
        "action-op-set-notes-to-append-notes", "action-op-set-notes-to-delete-transaction",
        "action-op-set-notes-to-prepend-notes", "action-op-then-back", "session-two-actions"
    ]
    private static let actionFieldCases: Set<String> = [
        "action-field-category-to-account", "action-field-category-to-amount", "action-field-category-to-cleared",
        "action-field-category-to-date", "action-field-category-to-notes", "action-field-category-to-payee",
        "action-field-internal-payee", "action-field-notes-to-account", "action-field-notes-to-amount",
        "action-field-notes-to-category", "action-field-notes-to-cleared", "action-field-notes-to-date",
        "action-field-notes-to-payee", "action-field-same"
    ]
    private static let resaveCases: Set<String> = [
        "action-append", "action-append-null", "action-delete", "action-delete-typed", "action-prepend",
        "action-prepend-empty", "action-set-account", "action-set-no-type", "action-set-notes-null",
        "action-set-payee", "action-set-wrong-type", "action-two", "stored-field-account-alias",
        "stored-field-payee-alias", "stored-type-missing", "stored-type-missing-amount", "stored-type-missing-id"
    ]
    private static let labelCases: Set<String> = [
        "labels-actions", "labels-fields", "labels-ops"
    ]
}
