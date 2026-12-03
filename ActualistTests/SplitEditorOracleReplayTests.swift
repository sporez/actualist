import Foundation
import Testing
@testable import Actualist

/// Replays the split editor contract (Actual's mobile transaction page and register batch delete)
/// through `TransactionEditorViewModel` and the real store.
@MainActor
struct SplitEditorOracleReplayTests {
    /// Read by the `@Test(arguments:)` macro outside the suite's main-actor isolation.
    nonisolated private static let replayedCaseIDs = [
        "convert-categorized", "convert-without-category-or-payee", "convert-partial-remaining",
        "convert-over-allocated", "convert-save-unbalanced", "convert-inflow", "convert-cleared", "convert-reconciled",
        "convert-starting-balance", "convert-off-budget", "convert-transfer-on-budget",
        "convert-transfer-cross-budget", "new-split-categorized", "new-split-without-category-or-payee",
        "add-third-after-convert", "add-third-new-transaction", "add-to-stored-split",
        "add-to-single-child-split", "add-after-deleting-middle-child", "add-to-reordered-split",
        "add-after-child-without-payee", "add-after-transfer-child", "add-to-reconciled-split",
        "delete-zero-child-of-three", "delete-child-of-three-unbalanced", "delete-child-of-three-then-rebalance",
        "delete-zero-child-of-two", "delete-child-of-two-unbalanced", "delete-child-of-two-then-rebalance",
        "delete-child-after-convert", "delete-both-children-after-convert", "delete-only-child",
        "delete-only-child-unbalanced", "delete-all-three-children", "delete-child-new-transaction",
        "delete-transfer-child-of-three", "delete-transfer-child-of-two", "delete-child-of-reconciled-split",
        "delete-transaction-split", "delete-transaction-split-with-transfer-child",
        "delete-transaction-reconciled-split", "delete-transaction-unbalanced-split",
        "parent-payee-change-fills-empty", "parent-payee-change-inherited", "parent-payee-to-transfer",
        "parent-account-change", "parent-account-to-off-budget", "off-budget-split-edit-notes",
        "parent-notes-edit", "parent-cleared-then-add", "child-transfer-on-new-split",
        "child-transfer-on-stored-child", "child-transfer-removed", "child-cross-budget-transfer",
        "child-notes-set-and-cleared", "child-category-cleared",
        "desktop-delete-child-of-three", "desktop-delete-child-of-two", "desktop-delete-only-child",
        "desktop-delete-transfer-child", "desktop-delete-child-of-reconciled-split", "desktop-delete-parent",
    ]

    @Test
    func manifestPartitionsEveryContractCase() throws {
        let cases = try SplitEditorOracleReplay.cases()
        let manifest = try OracleManifest(
            domain: SplitEditorOracleReplay.domain,
            manifestName: SplitEditorOracleReplay.manifestName,
            fileName: SplitEditorOracleReplay.fileName
        )
        let problems = manifest.partitionProblems(fixtureIDs: cases.ids, replayed: Self.replayedCaseIDs)
        #expect(problems.isEmpty, Comment(rawValue: problems.joined(separator: "\n")))
    }

    @Test(arguments: replayedCaseIDs)
    func replaysSplitEditorCase(caseID: String) async throws {
        let cases = try SplitEditorOracleReplay.cases()
        let entry = try cases.entry(caseID)
        var comparison = OracleComparison()
        comparison.compare(
            expected: try SplitEditorOracleReplay.expected(entry),
            actual: try await SplitEditorOracleReplay.replay(entry, world: cases.syntheticData)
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
        let unsavedAdd = take(Self.unsavedAddCases, [#"^rows\.txn$"#, #"^saved$"#])
        let collapse = take(Self.collapseCases, [
            #"^states\[\d\]\.(category|offersSplit|payee|remaining|split|splits)$"#, #"^unavailable$"#,
            #"^rows\.kid-\d\.\w+$"#, #"^rows\.txn\.(category|payee|isParent|error)$"#,
        ])
        let newPayee = take(Self.newSplitPayeeCases, [#"^states\[\d\]\.splits\[\d\]\.payee$"#, #"^rows\.new-\d\.payee$"#])
        let newTransfer = take(Self.newSplitTransferCases, [
            #"^states\[\d\]\.splits\[2\]\.category$"#, #"^rows\.new-1\.transfer$"#, #"^rows\.pair:new-1$"#,
        ])
        let newCategory = take(Self.newSplitCategoryCases, [#"^states\[\d\]\.splits\[2\]\.category$"#, #"^rows\.new-3\.category$"#])
        let newOrder = take(Self.newSplitOrderCases, [#"^rows\.new-1\.sortOrder$"#])
        let filledPayee = take(Self.filledPayeeCases, [#"^rows\.kid-2\.payee$"#])
        let hiddenPayee = take(Self.hiddenPayeeCases, [#"^states\[1\]\.splits\[\d\]\.payee$"#])
        let noSplit = take(Self.noSplitCases, [
            #"^states\[\d\]\.(category|offersSplit|payee|remaining|split|splits)$"#, #"^unavailable$"#,
            #"^rows\.(new-\d|pair:new-\d)$"#, #"^rows\.txn-pair\.\w+$"#, #"^rows\.txn\.(isParent|payee|transfer)$"#,
        ])
        let offBudget = take(Self.offBudgetCases, [
            #"^states\[\d\]\.(category|split|splits)$"#, #"^rows\.kid-\d\.\w+$"#, #"^rows\.txn\.isParent$"#,
        ])
        let transferParent = take(Self.transferParentCases, [
            #"^states\[1\]\.(category|split|splits)$"#, #"^rows\.kid-\d\.\w+$"#, #"^rows\.pair:txn$"#,
            #"^rows\.txn\.(isParent|transfer)$"#,
        ])
        let transferCategory = take(Self.transferCategoryCases, [
            #"^states\[1\]\.splits\[1\]\.category$"#, #"^rows\.kid-2\.category$"#,
        ])
        let unbalancedSave = take(Self.unbalancedSaveCases, [
            #"^saved$"#, #"^states\[3\]\.\w+$"#, #"^rows\.new-\d$"#, #"^rows\.txn\.(category|payee|isParent|error)$"#,
        ])

        #expect(remaining.isEmpty, Comment(rawValue: OracleComparison.report(caseID, remaining)))
        if let unsavedAdd {
            withKnownIssue("OP-185: adding a transaction after deleting one of its splits saves it, where Actual's mobile page saves nothing") {
                #expect(unsavedAdd.isEmpty, Comment(rawValue: OracleComparison.report(caseID, unsavedAdd)))
            }
        }
        if let collapse {
            withKnownIssue("OP-184: removing one of two splits unsplits the transaction, where Actual keeps a split with one") {
                #expect(collapse.isEmpty, Comment(rawValue: OracleComparison.report(caseID, collapse)))
            }
        }
        if let newPayee {
            withKnownIssue("OP-186: an added split has no payee, where Actual copies the last split's") {
                #expect(newPayee.isEmpty, Comment(rawValue: OracleComparison.report(caseID, newPayee)))
            }
        }
        if let newTransfer {
            withKnownIssue("OP-186: a split added after a transfer split is not a transfer, where Actual's copies the transfer payee") {
                #expect(newTransfer.isEmpty, Comment(rawValue: OracleComparison.report(caseID, newTransfer)))
            }
        }
        if let newCategory {
            withKnownIssue("OP-187: a split added before the first save has no category, where Actual gives it the transaction's") {
                #expect(newCategory.isEmpty, Comment(rawValue: OracleComparison.report(caseID, newCategory)))
            }
        }
        if let newOrder {
            withKnownIssue("OP-188: an added split is ordered by its position, where Actual orders it after the last split") {
                #expect(newOrder.isEmpty, Comment(rawValue: OracleComparison.report(caseID, newOrder)))
            }
        }
        if let filledPayee {
            withKnownIssue("OP-189: saving gives a split without a payee the transaction's payee, where Actual leaves it empty") {
                #expect(filledPayee.isEmpty, Comment(rawValue: OracleComparison.report(caseID, filledPayee)))
            }
        }
        if let hiddenPayee {
            withKnownIssue("OP-190: a new payee on a split transaction does not show on its splits until saved") {
                #expect(hiddenPayee.isEmpty, Comment(rawValue: OracleComparison.report(caseID, hiddenPayee)))
            }
        }
        if let noSplit {
            withKnownIssue("OP-191: no Split is offered for a transfer or off-budget transaction, where Actual's mobile page splits it") {
                #expect(noSplit.isEmpty, Comment(rawValue: OracleComparison.report(caseID, noSplit)))
            }
        }
        if let offBudget {
            withKnownIssue("OP-192: a split in an off-budget account opens unsplit and saving deletes its splits") {
                #expect(offBudget.isEmpty, Comment(rawValue: OracleComparison.report(caseID, offBudget)))
            }
        }
        if let transferParent {
            withKnownIssue("OP-193: a transfer payee on a split transaction deletes its splits and makes a transfer, where Actual keeps the split") {
                #expect(transferParent.isEmpty, Comment(rawValue: OracleComparison.report(caseID, transferParent)))
            }
        }
        if let transferCategory {
            withKnownIssue("OP-194: making a split a transfer to an off-budget account clears its category, where Actual keeps it") {
                #expect(transferCategory.isEmpty, Comment(rawValue: OracleComparison.report(caseID, transferCategory)))
            }
        }
        if let unbalancedSave {
            withKnownIssue("OP-195: a split that does not add up can be saved, where Actual's mobile page offers no save") {
                #expect(unbalancedSave.isEmpty, Comment(rawValue: OracleComparison.report(caseID, unbalancedSave)))
            }
        }
    }

    // The cases each registered difference affects (config/parity/known-divergences.json).
    private static let collapseCases: Set<String> = [
        "delete-zero-child-of-two", "delete-child-of-two-unbalanced", "delete-child-of-two-then-rebalance",
        "delete-child-after-convert", "delete-both-children-after-convert", "delete-all-three-children",
        "delete-child-new-transaction", "delete-transfer-child-of-two", "desktop-delete-child-of-two",
        "desktop-delete-child-of-reconciled-split",
    ]
    private static let unsavedAddCases: Set<String> = ["delete-child-new-transaction"]
    private static let newSplitPayeeCases: Set<String> = [
        "add-third-after-convert", "add-third-new-transaction", "add-to-stored-split", "add-to-single-child-split",
        "add-after-deleting-middle-child", "add-to-reordered-split", "add-after-child-without-payee",
        "add-after-transfer-child", "add-to-reconciled-split", "parent-cleared-then-add",
    ]
    private static let newSplitTransferCases: Set<String> = ["add-after-transfer-child"]
    private static let newSplitCategoryCases: Set<String> = ["add-third-after-convert", "add-third-new-transaction"]
    private static let newSplitOrderCases: Set<String> = ["add-after-deleting-middle-child", "add-to-reordered-split"]
    private static let filledPayeeCases: Set<String> = ["add-after-child-without-payee"]
    private static let hiddenPayeeCases: Set<String> = ["parent-payee-change-fills-empty", "parent-payee-change-inherited"]
    private static let noSplitCases: Set<String> = ["convert-off-budget", "convert-transfer-on-budget"]
    private static let offBudgetCases: Set<String> = ["off-budget-split-edit-notes", "parent-account-to-off-budget"]
    private static let transferParentCases: Set<String> = ["parent-payee-to-transfer"]
    private static let transferCategoryCases: Set<String> = ["child-cross-budget-transfer"]
    private static let unbalancedSaveCases: Set<String> = ["convert-save-unbalanced"]
}
