import Foundation
import Testing
@testable import Actualist

/// Replays the Transaction Query oracle contract (Q1 conditions, Q2 saved filters, Q3 split families, the
/// split modes, Q4 stored filters opened on the account page and edited here, and Q5 filters picked,
/// changed and deleted there and the uncategorized page) through the production query and saved-filter paths. The compared and excluded
/// fields are documented in `TransactionQueryOracleReplaySupport.swift` and
/// `scripts/transaction-query-parity/README.md`. The partition test accounts for every fixture case.
@MainActor
struct TransactionQueryOracleReplayTests {
    private static let domain = "TransactionQuery"
    private static let fileName = "transaction-query-contract.json"
    private static let manifestName = "transaction-query-manifest.json"

    /// Read by the `@Test(arguments:)` macro outside the suite's main-actor isolation.
    nonisolated private static let queryCaseIDs = [
        "q1-date-is-day",
        "q1-date-isapprox-day",
        "q1-date-gt-exclusive-lower",
        "q1-date-gte-inclusive-lower",
        "q1-date-lt-exclusive-upper",
        "q1-date-lte-inclusive-upper",
        "q1-date-isbetween-reversed",
        "q1-amount-isbetween-signed-reversed",
        "q1-amount-isbetween-inflow",
        "q1-amount-isbetween-outflow",
        "q1-amount-is",
        "q1-amount-isapprox",
        "q1-amount-gt",
        "q1-amount-gte",
        "q1-amount-lt",
        "q1-amount-lte",
        "q1-amount-inflow-gt",
        "q1-amount-inflow-lte",
        "q1-amount-inflow-is-zero",
        "q1-amount-outflow-gte",
        "q1-amount-outflow-lt",
        "q1-amount-outflow-isapprox",
        "q1-date-month-option",
        "q1-date-year-option",
        "q1-account-is",
        "q1-account-is-not",
        "q1-account-one-of",
        "q1-account-not-one-of",
        "q1-account-on-budget",
        "q1-account-off-budget",
        "q1-account-contains-name",
        "q1-account-matches-name",
        "q1-account-does-not-contain-name",
        "q1-payee-is-mapped-id",
        "q1-payee-is-not-null",
        "q1-payee-one-of",
        "q1-payee-not-one-of",
        "q1-payee-contains-name",
        "q1-payee-matches-name",
        "q1-payee-does-not-contain-name",
        "q1-payee-is-null",
        "q1-category-is-mapped-id",
        "q1-category-is-not-null",
        "q1-category-one-of",
        "q1-category-not-one-of",
        "q1-category-contains-name",
        "q1-category-matches-name",
        "q1-category-does-not-contain-name",
        "q1-category-is-null-uncategorized",
        "names-payee-contains-normalised",
        "names-payee-contains-wildcards",
        "names-payee-contains-percent",
        "names-payee-does-not-contain",
        "names-payee-matches-case",
        "names-payee-matches-empty",
        "names-payee-matches-invalid",
        "names-category-contains-literal",
        "names-account-contains-normalised",
        "condition-dp-payee-is-deleted",
        "condition-dp-payee-is-null",
        "condition-dp-payee-isnot-live",
        "condition-dp-payee-oneof",
        "q1-category-is-not",
        "q1-amount-inflow-isapprox",
        "q1-amount-inflow-lt",
        "q1-amount-outflow-is",
        "q1-amount-outflow-gt",
        "q1-amount-outflow-lte",
        "q3-date-family-grouping",
        "q3-account-family-grouping",
        "q3-payee-child-selects-family",
        "q3-category-child-selects-family",
        "q3-amount-range-child-selects-family",
        "q3-amount-child-selects-family",
        "q3-free-text-grouped-versus-physical",
        "clearance-cleared-yes",
        "clearance-cleared-no",
        "clearance-reconciled-yes",
        "clearance-reconciled-no",
        "clearance-cleared-yes-and-reconciled-yes",
        "clearance-cleared-yes-or-reconciled-yes",
        "clearance-cleared-yes-and-reconciled-no",
        "clearance-cleared-yes-or-reconciled-no",
        "clearance-cleared-no-and-reconciled-yes",
        "clearance-cleared-no-or-reconciled-yes",
        "clearance-cleared-no-and-reconciled-no",
        "clearance-cleared-no-or-reconciled-no",
        "clearance-date-and-cleared-yes",
        "clearance-date-or-cleared-no",
        "clearance-date-and-reconciled-no",
        "group-transfer-yes",
        "group-transfer-no",
        "group-payee-is-transfer-payee",
        "group-is-expense",
        "group-is-income",
        "group-is-hidden",
        "group-is-deleted",
        "group-is-nothing",
        "group-is-not-expense",
        "group-is-not-deleted",
        "group-is-not-nothing",
        "group-one-of",
        "group-one-of-deleted",
        "group-one-of-none",
        "group-not-one-of",
        "group-contains",
        "group-does-not-contain",
        "group-matches",
        "group-matches-empty",
        "group-transfer-no-and-nothing",
        "group-transfer-yes-or-income",
        "group-category-nothing-or-hidden",
        "value-account-is-not-empty",
        "value-account-is-empty",
        "value-account-not-one-of-empty",
        "value-account-one-of-empty",
        "value-account-one-of-empty-and-id",
        "value-account-not-one-of-none",
        "value-payee-is-empty",
        "value-payee-is-not-empty",
        "value-payee-one-of-null-and-id",
        "value-payee-not-one-of-null-and-id",
        "value-payee-not-one-of-null-and-empty",
        "value-category-is-not-empty",
        "value-category-is-space",
        "value-category-is-not-space",
        "value-group-is-not-empty",
        "value-payee-contains-empty-text",
        "value-payee-doesnotcontain-empty-text",
        "value-payee-matches-empty-text",
        "value-category-contains-empty-text",
        "value-group-contains-empty-text",
        "value-deleted-account-is",
        "value-deleted-account-is-not",
        "value-deleted-account-one-of",
        "value-deleted-account-not-one-of",
        "value-deleted-account-is-not-live",
        "value-deleted-account-is-nothing",
        "value-deleted-account-is-not-nothing",
        "value-deleted-account-on-budget",
        "value-deleted-account-off-budget",
        "value-deleted-account-contains",
        "value-deleted-account-does-not-contain",
        "value-deleted-account-matches-empty",
    ]

    nonisolated private static let savedFilterCaseIDs = [
        "q2-exact-condition-equivalence",
        "q2-reordered-condition-equivalence",
        "q2-duplicate-condition-multiplicity",
        "q2-number-versus-string-value",
        "q2-options-key-order",
        "q2-single-condition-and-versus-or",
        "q2-multiple-condition-and-versus-or-control",
        "q2-duplicate-live-name-precedes-condition-check",
    ]

    nonisolated private static let splitModeCaseIDs = [
        "split-modes-two-child-family",
        "child-note-search",
        "dead-parent-excludes-orphan",
        "flag-disagreement-parent-id-without-is-child",
        "default-order",
    ]

    nonisolated private static let choicesCaseID = "group-choices"

    nonisolated private static let displayCaseIDs = [
        "display-deleted-payee",
    ]

    nonisolated private static let openedRangeCaseIDs = [
        "opened-date-range",
        "opened-date-range-extra-keys",
        "opened-amount-range",
        "opened-amount-range-extra-keys",
        "opened-amount-range-outflow-extra-keys",
        "opened-range-extra-keys-or-account",
        "opened-extra-report-date",
        "opened-extra-report-inflow",
        "opened-extra-report-outflow",
        "opened-extra-report-drilldown",
        "opened-extra-date-note",
        "opened-extra-date-month-on-day",
        "opened-extra-date-year-on-month",
        "opened-extra-date-range-option",
        "opened-extra-amount-month",
        "opened-extra-amount-text-inflow",
        "opened-extra-amount-number-outflow",
        "opened-extra-amount-empty-directions",
        "opened-extra-amount-both-directions",
        "opened-extra-amount-range-text-outflow",
        "opened-extra-amount-range-note",
        "opened-extra-id-option",
        "opened-extra-flag-option",
        "opened-extra-notes-option",
        "opened-extra-unknown-key",
        "opened-extra-wrong-type",
        "opened-account-field-in-family",
        "opened-extra-unknown-key-or-date",
    ]

    /// Actual leaves the condition out and lists what the others select.
    nonisolated private static let droppedConditionCaseIDs = [
        "opened-notes-contains-empty-beside-valid-and",
        "opened-notes-contains-empty-alone-and",
        "opened-notes-contains-empty-beside-valid-or",
        "opened-notes-contains-empty-alone-or",
        "opened-notes-matches-empty-beside-valid-and",
        "opened-notes-matches-empty-alone-and",
        "opened-notes-matches-empty-beside-valid-or",
        "opened-notes-matches-empty-alone-or",
        "opened-notes-hastags-empty-beside-valid-and",
        "opened-notes-hastags-empty-alone-and",
        "opened-notes-hastags-empty-beside-valid-or",
        "opened-notes-hastags-empty-alone-or",
        "opened-notes-is-null-beside-valid-and",
        "opened-notes-is-null-alone-and",
        "opened-notes-is-null-beside-valid-or",
        "opened-notes-is-null-alone-or",
        "opened-cleared-null-beside-valid-and",
        "opened-cleared-null-alone-and",
        "opened-cleared-null-beside-valid-or",
        "opened-cleared-null-alone-or",
        "opened-cleared-isnot-beside-valid-and",
        "opened-cleared-isnot-alone-and",
        "opened-cleared-isnot-beside-valid-or",
        "opened-cleared-isnot-alone-or",
        "opened-date-empty-beside-valid-and",
        "opened-date-empty-alone-and",
        "opened-date-empty-beside-valid-or",
        "opened-date-empty-alone-or",
        "opened-date-gt-month-beside-valid-and",
        "opened-date-gt-month-alone-and",
        "opened-date-gt-month-beside-valid-or",
        "opened-date-gt-month-alone-or",
        "opened-amount-text-beside-valid-and",
        "opened-amount-text-alone-and",
        "opened-amount-text-beside-valid-or",
        "opened-amount-text-alone-or",
        "opened-amount-null-beside-valid-and",
        "opened-amount-null-alone-and",
        "opened-amount-null-beside-valid-or",
        "opened-amount-null-alone-or",
        "opened-date-range-month-bounds-beside-valid-and",
        "opened-date-range-month-bounds-alone-and",
        "opened-date-range-month-bounds-beside-valid-or",
        "opened-date-range-month-bounds-alone-or",
        "opened-account-oneof-text-beside-valid-and",
        "opened-account-oneof-text-alone-and",
        "opened-account-oneof-text-beside-valid-or",
        "opened-account-oneof-text-alone-or",
        "opened-unknown-operator-beside-valid-and",
        "opened-unknown-operator-alone-and",
        "opened-unknown-operator-beside-valid-or",
        "opened-unknown-operator-alone-or",
        "opened-missing-value-beside-valid-and",
        "opened-missing-value-alone-and",
        "opened-missing-value-beside-valid-or",
        "opened-missing-value-alone-or",
        "opened-missing-operator-beside-valid-and",
        "opened-missing-operator-alone-and",
        "opened-missing-operator-beside-valid-or",
        "opened-missing-operator-alone-or",
    ]

    /// Actual leaves the condition out too, and its page then fails before it lists anything.
    nonisolated private static let failedPageCaseIDs = [
        "opened-cleared-number-beside-valid-and",
        "opened-cleared-number-alone-and",
        "opened-cleared-number-beside-valid-or",
        "opened-cleared-number-alone-or",
        "opened-cleared-text-beside-valid-and",
        "opened-cleared-text-alone-and",
        "opened-cleared-text-beside-valid-or",
        "opened-cleared-text-alone-or",
        "opened-date-impossible-beside-valid-and",
        "opened-date-impossible-alone-and",
        "opened-date-impossible-beside-valid-or",
        "opened-date-impossible-alone-or",
        "opened-amount-range-one-bound-beside-valid-and",
        "opened-amount-range-one-bound-alone-and",
        "opened-amount-range-one-bound-beside-valid-or",
        "opened-amount-range-one-bound-alone-or",
        "opened-unknown-field-beside-valid-and",
        "opened-unknown-field-alone-and",
        "opened-unknown-field-beside-valid-or",
        "opened-unknown-field-alone-or",
    ]

    nonisolated private static let oldPayeeFieldCaseIDs = [
        "opened-description-field-beside-valid-and",
        "opened-description-field-alone-and",
        "opened-description-field-beside-valid-or",
        "opened-description-field-alone-or",
    ]

    /// The edit each round trip makes in the filter editor, by the index of the condition it opened with.
    private static let roundTripEdits: [String: @MainActor (TransactionFilterWorkflow) throws -> Void] = [
        "roundtrip-cleared-to-no": { $0.drafts[try Self.index(0, in: $0)].flag = false },
        "roundtrip-add-cleared-beside-month": { workflow in
            let index = try #require(workflow.drafts.firstIndex { $0.field == .cleared })
            workflow.drafts[index].flag = true
        },
        "roundtrip-first-on-budget-to-off": { $0.drafts[try Self.index(0, in: $0)].identifier.operation = .isOffBudget },
        "roundtrip-remove-first-on-budget": { $0.removeCondition($0.drafts[try Self.index(0, in: $0)].id) },
        "roundtrip-second-duplicate-changed": { $0.drafts[try Self.index(1, in: $0)].identifier.selectedIDs = ["acct-on-1"] },
        "roundtrip-date-range-second-bound": { workflow in
            let day = try #require(TransactionQueryDay(rawValue: "2026-09-21"))
            workflow.drafts[try Self.index(0, in: workflow)].date.endDate = try #require(TransactionFilterDateDraft.date(from: day))
        },
        "roundtrip-amount-range-first-bound": { $0.drafts[try Self.index(0, in: $0)].amount.text = "-5.00" },
        "roundtrip-report-drilldown-add-cleared": { workflow in
            let index = try #require(workflow.drafts.firstIndex { $0.field == .cleared })
            workflow.drafts[index].flag = false
        },
        "roundtrip-unknown-keys-kept": { $0.removeCondition($0.drafts[try Self.index(1, in: $0)].id) },
        "roundtrip-empty-text-changed": { workflow in
            let index = try #require(workflow.drafts.firstIndex { $0.field == .payee })
            workflow.drafts[index].identifier.text = "exact"
        },
        "roundtrip-group-changed-beside-transfer": {
            $0.drafts[try Self.index(0, in: $0)].identifier.selectedIDs = ["group-hidden"]
        },
        "roundtrip-transfer-to-yes": { $0.drafts[try Self.index(1, in: $0)].flag = true },
        "roundtrip-notes-reference-kept": { $0.drafts[try Self.index(1, in: $0)].flag = false },
        "roundtrip-notes-text-changed": { $0.drafts[try Self.index(0, in: $0)].notes.text = "bean" },
        "roundtrip-notes-add-tags": { workflow in
            let index = try #require(workflow.drafts.firstIndex { $0.field == .notes })
            workflow.drafts[index].notes = TransactionFilterNotesDraft(operation: .hasAnyTag, text: "work #a.b")
        },
    ]

    nonisolated private static let roundTripCaseIDs = [
        "roundtrip-cleared-to-no",
        "roundtrip-add-cleared-beside-month",
        "roundtrip-first-on-budget-to-off",
        "roundtrip-remove-first-on-budget",
        "roundtrip-second-duplicate-changed",
        "roundtrip-date-range-second-bound",
        "roundtrip-amount-range-first-bound",
        "roundtrip-report-drilldown-add-cleared",
        "roundtrip-unknown-keys-kept",
        "roundtrip-empty-text-changed",
        "roundtrip-group-changed-beside-transfer",
        "roundtrip-transfer-to-yes",
        "roundtrip-notes-reference-kept",
        "roundtrip-notes-text-changed",
        "roundtrip-notes-add-tags",
    ]

    nonisolated private static let selectionCaseIDs = [
        "selection-add-and-change-condition",
        "selection-saved-replaces-saved",
        "selection-saved-replaces-unsaved",
        "selection-delete-active",
    ]

    nonisolated private static let uncategorizedCaseIDs = [
        "uncategorized-plain-everywhere",
        "uncategorized-plain-in-account",
        "uncategorized-cleared-yes-everywhere",
        "uncategorized-cleared-yes-in-account",
        "uncategorized-shop-and-cleared-no-everywhere",
        "uncategorized-shop-and-cleared-no-in-account",
        "uncategorized-cleared-yes-or-large-everywhere",
        "uncategorized-cleared-yes-or-large-in-account",
    ]

    nonisolated private static let writtenCaseIDs = [
        "written-dates",
        "written-amounts",
        "written-accounts",
        "written-payees",
        "written-categories",
        "written-category-groups",
        "written-notes",
        "written-reconciled",
        "written-transfer",
    ]

    nonisolated private static let updateCaseIDs = [
        "update-web-condition",
        "update-web-name",
        "update-web-and-to-or",
        "update-here-condition",
        "update-here-name",
        "update-here-or-to-and",
    ]

    /// The drafts that came from the filter, in the order the editor lists them.
    private static func index(_ condition: Int, in workflow: TransactionFilterWorkflow) throws -> Int {
        let seeded = workflow.drafts.indices.filter { workflow.drafts[$0].source != nil }
        return try #require(seeded.indices.contains(condition) ? seeded[condition] : nil)
    }

    private static var replayedCaseIDs: [String] {
        queryCaseIDs + savedFilterCaseIDs + splitModeCaseIDs + displayCaseIDs + openedRangeCaseIDs
            + TransactionQueryTextCases.ids + droppedConditionCaseIDs + failedPageCaseIDs + oldPayeeFieldCaseIDs + roundTripCaseIDs
            + selectionCaseIDs + uncategorizedCaseIDs + writtenCaseIDs + updateCaseIDs + [choicesCaseID]
    }

    @Test func fixtureMatchesThePinnedOracle() throws {
        let pin = try ParityOraclePin.load()
        let root = try Self.loadRoot()
        let oracle = try OracleJSON.object(root["oracle"], "oracle")
        #expect(oracle["tag"] as? String == pin.tag)
        #expect(oracle["commit"] as? String == pin.commit)
        let manifestURL = try ParityOraclePin.fixtureURL(Self.domain).appending(path: Self.manifestName)
        guard FileManager.default.fileExists(atPath: manifestURL.path) else {
            throw OracleReplayError.missingFixture(manifestURL.path)
        }
        let manifest = try OracleJSON.object(
            OracleJSONFileCache.jsonObject(at: manifestURL),
            Self.manifestName
        )
        let actual = try OracleJSON.object(manifest["actual"], "actual")
        #expect(actual["tag"] as? String == pin.tag)
        #expect(actual["commit"] as? String == pin.commit)
    }

    @Test(arguments: queryCaseIDs)
    func replaysQueryCase(caseID: String) async throws {
        let entry = try Self.cases.get().entry(caseID)
        let world = try Self.world(named: OracleJSON.string(entry, "world"))
        let actual = try await TransactionQueryOracleReplay.replayQuery(
            entry, world: world, makeDirectory: Self.makeDirectory
        )
        Self.assertReplay(caseID, expected: try TransactionQueryOracleReplay.expectedQuery(entry), actual: actual)
    }

    @Test(arguments: savedFilterCaseIDs)
    func replaysSavedFilterCase(caseID: String) async throws {
        let entry = try Self.cases.get().entry(caseID)
        let actual = try await TransactionQueryOracleReplay.replayFilterCase(entry, makeDirectory: Self.makeDirectory)
        Self.assertReplay(caseID, expected: try TransactionQueryOracleReplay.expectedFilterCase(entry), actual: actual)
    }

    @Test(arguments: splitModeCaseIDs)
    func replaysSplitModeCase(caseID: String) async throws {
        let entry = try Self.cases.get().entry(caseID)
        let world = try Self.world(named: OracleJSON.string(entry, "world"))
        let actual = try await TransactionQueryOracleReplay.replaySplitModes(
            entry, world: world, makeDirectory: Self.makeDirectory
        )
        Self.assertReplay(caseID, expected: try TransactionQueryOracleReplay.expectedSplitModes(entry), actual: actual)
    }

    @Test(arguments: displayCaseIDs)
    func replaysDisplayCase(caseID: String) async throws {
        let entry = try Self.cases.get().entry(caseID)
        let world = try Self.world(named: OracleJSON.string(entry, "world"))
        let actual = try await TransactionQueryOracleReplay.replayDisplay(
            entry, world: world, makeDirectory: Self.makeDirectory
        )
        Self.assertReplay(caseID, expected: try TransactionQueryOracleReplay.expectedDisplay(entry), actual: actual)
    }

    /// Matching the failed page means applying nothing, never listing no rows.
    @Test(arguments: openedRangeCaseIDs + failedPageCaseIDs)
    func replaysOpenedFilterCase(caseID: String) async throws {
        let (expected, actual) = try await Self.opened(caseID)
        Self.assertReplay(caseID, expected: expected, actual: actual)
    }

    /// The pickers of More Filters offer what the web's do, whichever kind of budget it is.
    @Test(arguments: [nil, "envelope", "tracking"])
    func offersTheSameCategoriesAndGroups(budgetType: String?) async throws {
        let entry = try Self.cases.get().entry(Self.choicesCaseID)
        let choices = try await TransactionQueryOracleReplay.categoryChoices(
            world: Self.world(named: OracleJSON.string(entry, "world")), budgetType: budgetType, makeDirectory: Self.makeDirectory
        )
        #expect(choices.groups.map(\.id).sorted() == entry["groupIDs"] as? [String])
        #expect(choices.categories.compactMap(\.id).sorted() == entry["categoryIDs"] as? [String])
    }

    /// A query that fails in Actual fails here too, or the stored filter is not applied. It never lists
    /// no rows instead.
    @Test(arguments: TransactionQueryTextCases.ids)
    func replaysTextCase(caseID: String) async throws {
        let entry = try Self.cases.get().entry(caseID)
        let actual = try await TransactionQueryOracleReplay.replayText(
            entry, world: Self.world(named: OracleJSON.string(entry, "world")), makeDirectory: Self.makeDirectory
        )
        Self.assertReplay(caseID, expected: try TransactionQueryOracleReplay.expectedText(entry), actual: actual)
    }

    @Test(arguments: droppedConditionCaseIDs)
    func refusesAFilterWithAConditionActualLeavesOut(caseID: String) async throws {
        let (expected, actual) = try await Self.opened(caseID)
        #expect(expected.field("buildsEveryCondition") == TransactionQueryOracleReplay.flag(false))
        #expect(actual.field("buildsEveryCondition") == TransactionQueryOracleReplay.flag(false))
        #expect(actual.field("result") == TransactionQueryOracleReplay.nothingApplied)
        withKnownIssue("OP-280: a filter with a condition Actual cannot build is refused whole, where Actual lists what the other conditions select") {
            #expect(actual.field("result") == expected.field("result"))
        }
    }

    @Test(arguments: oldPayeeFieldCaseIDs)
    func readsTheOldPayeeFieldAsAPayee(caseID: String) async throws {
        let (expected, actual) = try await Self.opened(caseID)
        // Actual's compiler has no such field, and its page then failed.
        #expect(expected.field("buildsEveryCondition") == TransactionQueryOracleReplay.flag(false))
        #expect(expected.field("result") == TransactionQueryOracleReplay.nothingApplied)
        let (_, renamed) = try await Self.opened(caseID, renaming: ["description": "payee"])
        #expect(actual == renamed && actual.field("result")?.field("rootIDs") != nil)
        withKnownIssue("OP-281: a condition stored under the old payee field name runs as a payee condition, which Actual cannot build") {
            #expect(actual == expected)
        }
    }

    @Test(arguments: roundTripCaseIDs)
    func replaysRoundTripCase(caseID: String) async throws {
        let entry = try Self.cases.get().entry(caseID)
        let actual = try await TransactionQueryOracleReplay.replayRoundTrip(
            entry, world: Self.world(named: OracleJSON.string(entry, "world")),
            edit: try #require(Self.roundTripEdits[caseID]), makeDirectory: Self.makeDirectory
        )
        Self.assertReplay(caseID, expected: try TransactionQueryOracleReplay.expectedRoundTrip(entry), actual: actual)
    }

    @Test(arguments: writtenCaseIDs)
    func replaysWrittenCase(caseID: String) async throws {
        let entry = try Self.cases.get().entry(caseID)
        let actual = try await TransactionQueryOracleReplay.replayWritten(
            entry, world: Self.world(named: OracleJSON.string(entry, "world")), makeDirectory: Self.makeDirectory
        )
        Self.assertReplay(caseID, expected: try TransactionQueryOracleReplay.expectedWritten(entry), actual: actual)
    }

    @Test(arguments: updateCaseIDs)
    func replaysUpdateCase(caseID: String) async throws {
        let entry = try Self.cases.get().entry(caseID)
        let (stored, sent) = try await TransactionQueryOracleReplay.replayUpdate(
            entry, world: Self.world(named: OracleJSON.string(entry, "world")), makeDirectory: Self.makeDirectory
        )
        Self.assertReplay(caseID, expected: try TransactionQueryOracleReplay.expectedUpdate(entry), actual: stored)

        // Every message of both, whole and in column order. Here a new name is written alone, and a changed
        // condition or join as the conditions with their join.
        let (before, after) = (try TransactionQueryOracleReplay.updatedRow(entry, "from"), try TransactionQueryOracleReplay.updatedRow(entry, "updated"))
        let isRename = before.field("name") != after.field("name")
        let (written, leftOut) = isRename ? (["name"], ["conditions", "conditions_op"]) : (["conditions", "conditions_op"], ["name"])
        let sentByActual = try TransactionQueryOracleReplay.messagesOfActual(entry)
        #expect(sentByActual == TransactionQueryOracleReplay.messages(writing: ["conditions", "conditions_op", "name"], of: after))
        #expect(sent == TransactionQueryOracleReplay.messages(writing: written, of: after))
        #expect(
            TransactionQueryOracleReplay.messages(writing: leftOut, of: after) == TransactionQueryOracleReplay.messages(writing: leftOut, of: before)
        )
        withKnownIssue("OP-284: an update leaves out the cells it does not change, where Actual writes the name, the conditions and the join every time") {
            #expect(sent == sentByActual)
        }
    }

    /// A quick filter is not among these cases. Actual has none; adding a condition there is what More
    /// Filters does here. `TransactionFilterReplacementTests` covers quick filters.
    @Test(arguments: selectionCaseIDs)
    func replaysSelectionCase(caseID: String) async throws {
        let entry = try Self.cases.get().entry(caseID)
        let expected = try TransactionQueryOracleReplay.expectedSelection(entry)
        let (steps, deletions) = try await TransactionQueryOracleReplay.replaySelection(
            entry, planned: OracleJSON.objects(entry["planned"], "planned"),
            world: Self.world(named: OracleJSON.string(entry, "world")), makeDirectory: Self.makeDirectory
        )
        try #require(steps.count == expected.count)
        for (index, step) in steps.enumerated() {
            let place = "\(caseID) step \(index + 1)"
            if step.action == "delete-active" {
                // Strict: the name is gone in both, and here every row and condition stays.
                let before = steps[index - 1].state
                #expect(step.state.field("savedFilterID") == .null && expected[index].field("savedFilterID") == .null)
                for field in ["conditions", "join", "rows"] { #expect(step.state.field(field) == before.field(field), "\(place)") }
                withKnownIssue("OP-282: deleting the active saved filter keeps its rows as unsaved conditions, where Actual clears the list") {
                    #expect(step.state == expected[index], "\(place)")
                }
                continue
            }
            // Only the pick over unsaved conditions asks.
            #expect((step.beforeAnswer != nil) == (caseID == "selection-saved-replaces-unsaved" && index == 1), "\(place)")
            if let beforeAnswer = step.beforeAnswer {
                #expect(beforeAnswer == steps[index - 1].state, "\(place)")
                withKnownIssue("OP-283: a saved filter picked over unsaved conditions asks first, where Actual replaces them at once") {
                    #expect(beforeAnswer == expected[index], "\(place)")
                }
            }
            Self.assertReplay(place, expected: expected[index], actual: step.state)
        }
        #expect(deletions == (try TransactionQueryOracleReplay.expectedDeletions(entry)))
    }

    @Test(arguments: uncategorizedCaseIDs)
    func replaysUncategorizedCase(caseID: String) async throws {
        let entry = try Self.cases.get().entry(caseID)
        let actual = try await TransactionQueryOracleReplay.replayUncategorized(
            entry, world: Self.world(named: OracleJSON.string(entry, "world")), makeDirectory: Self.makeDirectory
        )
        let expected = try TransactionQueryOracleReplay.expectedQuery(OracleJSON.object(entry["page"], "page"))
        Self.assertReplay(caseID, expected: expected, actual: actual)
    }

    private static func opened(
        _ caseID: String, renaming: [String: String] = [:]
    ) async throws -> (expected: OracleValue, actual: OracleValue) {
        let entry = try cases.get().entry(caseID)
        let actual = try await TransactionQueryOracleReplay.replayOpened(
            entry, world: world(named: OracleJSON.string(entry, "world")), renaming: renaming, makeDirectory: makeDirectory
        )
        return (try TransactionQueryOracleReplay.expectedOpened(entry), actual)
    }

    @Test func partitionsEveryTransactionQueryFixtureCase() throws {
        let manifest = try OracleManifest(domain: Self.domain, manifestName: Self.manifestName, fileName: Self.fileName)
        let problems = manifest.partitionProblems(fixtureIDs: try Self.cases.get().ids, replayed: Self.replayedCaseIDs)
        #expect(problems.isEmpty, Comment(rawValue: problems.joined(separator: "; ")))
        #expect(manifest.oracleOnly.isEmpty)
    }

    // MARK: - Comparison

    /// Field paths (index suffixes dropped) that a registered divergence accounts for. Every other
    /// mismatch of the case stays a strict failure.
    private static let divergences: [String: (op: String, paths: Set<String>)] = [
        "q3-free-text-grouped-versus-physical": ("OP-78", ["rootIDs", "displayedIDs", "contextIDs", "unmatchedIDs"]),
        "dead-parent-excludes-orphan": ("OP-79", ["results.all.ids"]),
    ]

    private static func assertReplay(_ caseID: String, expected: OracleValue, actual: OracleValue) {
        var comparison = OracleComparison()
        comparison.compare(expected: expected, actual: actual)
        let mismatches = comparison.mismatches
        guard let divergence = divergences[caseID] else {
            #expect(mismatches.isEmpty, Comment(rawValue: OracleComparison.report(caseID, mismatches)))
            return
        }

        let known = mismatches.filter { divergence.paths.contains($0.path.replacingOccurrences(of: #"\[\d+\]"#, with: "", options: .regularExpression)) }
        let strict = mismatches.filter { mismatch in !known.contains(mismatch) }
        #expect(strict.isEmpty, Comment(rawValue: OracleComparison.report(caseID, strict)))
        let report = Comment(rawValue: OracleComparison.report(caseID, known))
        switch divergence.op {
        case "OP-78":
            #expect(actual.field("rootIDs") == .array([.string("family-target")]))
            withKnownIssue("OP-78: free-text search returns the matching child alone, where Actual groups it to the parent") {
                #expect(known.isEmpty, report)
            }
        case "OP-79":
            #expect(actual.field("results")?.field("all")?.field("ids") == .array([.string("simple")]))
            withKnownIssue("OP-79: the all-rows read hides children of a deleted or missing parent") {
                #expect(known.isEmpty, report)
            }
        default:
            Issue.record("divergence \(divergence.op) has no known-issue wrapper")
        }
    }

    // MARK: - Fixture access

    /// The fixture's cases by ID, never changed once built. Building them checks the ID of every case, so
    /// the suite does it once and not again for each case. A fixture that cannot be read fails every case.
    /// Replays read their outputs from the whole entry; `outputKey` only matters to `expected(_:)`, unused here.
    private static let cases = Result {
        try OracleFixtureCases(domain: domain, fileName: fileName, outputKey: "physical")
    }

    private static func loadRoot() throws -> [String: Any] {
        let url = try ParityOraclePin.fixtureURL(domain).appending(path: fileName)
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw OracleReplayError.missingFixture(url.path)
        }
        return try OracleJSON.object(OracleJSONFileCache.jsonObject(at: url), fileName)
    }

    /// One of the fixture's top-level `worlds`: the rows a case starts from.
    private static func world(named name: String) throws -> [String: Any] {
        let worlds = try OracleJSON.object(loadRoot()["worlds"], "worlds")
        return try OracleJSON.object(worlds[name], "world \(name)")
    }

    private static func makeDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "TransactionQueryOracleReplay-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }
}
