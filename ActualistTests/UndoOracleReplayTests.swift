import Foundation
import Testing
@testable import Actualist

/// Replays the Undo oracle contract through the production History undo and, from the Payees
/// contract, the one-step payee undo. Each parameterized test covers every case id of its fixture;
/// the partition test accounts for both manifests. The compared and excluded fields are documented
/// in `UndoOracleReplaySupport.swift` and `scripts/undo-parity/README.md`.
@MainActor
struct UndoOracleReplayTests {
    private static let domain = "Undo"
    private static let fileName = "undo-contract.json"
    private static let payeeDomain = "Payees"
    private static let payeeFileName = "payees-contract.json"

    /// Read by the `@Test(arguments:)` macro outside the suite's main-actor isolation.
    nonisolated private static let replayedCaseIDs = [
        "assign-groceries",
        "move-dining-to-groceries",
        "create-simple",
        "edit-amount-payee",
        "edit-to-transfer",
        "edit-to-transfer-off-budget",
        "edit-to-transfer-merged-category",
        "edit-to-transfer-uncategorized",
        "delete-simple",
        "delete-split",
        "delete-split-with-transfer",
        "delete-transfer",
        "categorize-uncat",
        "batch-delete",
        "batch-categorize",
        "make-transfer-split-line",
        "make-transfer-deleted-category",
        "make-transfer-merged-category",
        "make-transfer-deleted-schedule",
        "make-transfer-uncategorized",
        "make-transfer-unmapped-category",
        "make-transfer-text-flags",
        "template-overwrite-month-with-rows",
        "template-overwrite-month-without-rows",
        "template-fill-empty",
        "template-single-goal-only",
        "template-single-orphan-only",
    ]

    /// The reconcile cases, compared undo by undo.
    nonisolated private static let reconcileCaseIDs = [
        "reconcile-adjustment-first-time",
        "reconcile-adjustment-after-earlier",
        "reconcile-nothing-to-lock",
        "reconcile-exit-with-difference",
        "reconcile-twice",
        "reconcile-both-transfer-accounts",
        "reconcile-unlock-simple",
        "reconcile-unlock-split",
        "reconcile-edit-locked-then-again",
        "reconcile-edit-unlock-then-again",
    ]

    /// The Payees fixture cases whose recorded undo this suite replays.
    nonisolated private static let replayedPayeeCaseIDs = [
        "create-plain",
        "create-trimmed",
        "create-padded-duplicate",
        "create-account-name",
        "create-normalised-padded",
        "rename-plain",
        "rename-trimmed",
        "rename-unchanged",
        "rename-case-only",
        "merge-one",
        "merge-two",
        "merge-rule-referenced",
        "delete-unused",
        "delete-two-unused",
        "delete-with-transactions",
        "delete-rule-condition",
        "delete-rule-action",
        "delete-deleted-txn-only",
        "delete-mixed",
        "favorite-one",
        "unfavorite-one",
        "favorite-selection-mixed",
        "learn-off-one",
        "learn-on-one",
        "learn-selection-mixed",
        "learn-global-on",
    ]

    @Test(arguments: replayedCaseIDs)
    func replaysUndoCase(caseID: String) async throws {
        let cases = try OracleFixtureCases(domain: Self.domain, fileName: Self.fileName, outputKey: "rowsAfterUndo")
        let entry = try cases.entry(caseID)
        let actual = try await UndoOracleReplay.replay(entry: entry, world: try Self.world(Self.domain, Self.fileName))
        let expected = try UndoOracleReplay.expected(entry)
        var comparison = OracleComparison()
        comparison.compare(expected: expected, actual: actual)
        // Array-size mismatches name only the counts, so a failure also carries both whole values.
        let values = "\nexpected \(expected.canonical)\nactual \(actual.canonical)"
        let divergences = Self.divergences[caseID] ?? []
        let strict = comparison.mismatches.filter { mismatch in
            !divergences.contains { $0.covers(mismatch.path) }
        }
        #expect(strict.isEmpty, Comment(rawValue: OracleComparison.report(caseID, strict) + values))
        for divergence in divergences {
            let known = comparison.mismatches.filter { divergence.covers($0.path) }
            let report = Comment(rawValue: OracleComparison.report(caseID, known) + values)
            switch divergence.op {
            case "OP-279":
                withKnownIssue("OP-279: Make Transfer and its undo send only the cells that change") {
                    #expect(known.isEmpty, report)
                }
            case "OP-285":
                withKnownIssue("OP-285: undoing an edit that made a transfer writes no category that did not change") {
                    #expect(known.isEmpty, report)
                }
            case "OP-122":
                withKnownIssue("OP-122: undoing a move clears no Reassigned note") {
                    #expect(known.isEmpty, report)
                }
            case "OP-181":
                withKnownIssue("OP-181: undoing Apply Templates writes no cleared goal for a category without a template") {
                    #expect(known.isEmpty, report)
                }
            case "OP-128":
                withKnownIssue("OP-128: Apply Templates creates no empty row for a category without a template or goal") {
                    #expect(known.isEmpty, report)
                }
            default:
                Issue.record("divergence \(divergence.op) has no known-issue wrapper")
            }
        }
    }

    @Test(arguments: reconcileCaseIDs, [false, true])
    func replaysReconcileCaseUndoByUndo(caseID: String, reopensBetweenUndos: Bool) async throws {
        let cases = try OracleFixtureCases(domain: Self.domain, fileName: Self.fileName, outputKey: "rowsAfterUndo")
        let entry = try cases.entry(caseID)
        let actual = try await UndoReconcileOracleReplay.replay(
            entry: entry, world: try Self.world(Self.domain, Self.fileName), reopensBetweenUndos: reopensBetweenUndos
        )
        var comparison = OracleComparison()
        comparison.compare(
            expected: UndoReconcileOracleReplay.withoutWrites(try UndoReconcileOracleReplay.expected(entry)),
            actual: UndoReconcileOracleReplay.withoutWrites(actual)
        )
        #expect(comparison.mismatches.isEmpty, Comment(rawValue: OracleComparison.report(caseID, comparison.mismatches)))
    }

    /// Every net write of every undo. Actual's undo also sends cells that already hold the value, and
    /// Actualist leaves out exactly those in `omittedUndoWrites`. The comparison with Actual's whole list is
    /// expected to fail only for the undos listed there; what may differ is checked outside the known issue.
    @Test(arguments: reconcileCaseIDs)
    func reconcileUndoSendsOnlyTheWritesItNeeds(caseID: String) async throws {
        let cases = try OracleFixtureCases(domain: Self.domain, fileName: Self.fileName, outputKey: "rowsAfterUndo")
        let entry = try cases.entry(caseID)
        let expected = try UndoReconcileOracleReplay.undoWrites(UndoReconcileOracleReplay.expected(entry))
        let actual = try UndoReconcileOracleReplay.undoWrites(await UndoReconcileOracleReplay.replay(
            entry: entry, world: try Self.world(Self.domain, Self.fileName), reopensBetweenUndos: false
        ))
        let omitted = Self.omittedUndoWrites[caseID] ?? [:]
        try #require(actual.count == expected.count)
        #expect(omitted.keys.allSatisfy(expected.indices.contains))

        for (index, step) in expected.enumerated() {
            let sent = actual[index].all
            let cells = omitted[index] ?? []
            let values = Comment(rawValue: "\(caseID) undo \(index + 1)\nexpected \(step.all)\nactual \(sent)")
            #expect(Set(step.unchanged.map(\.cell)) == cells, values)
            #expect(actual[index].unchanged.isEmpty, values)
            guard !cells.isEmpty else {
                #expect(sent == step.all, values)
                continue
            }
            #expect(sent == step.all.filter { !cells.contains($0.cell) }, values)
            withKnownIssue("OP-278: a reconciliation undo sends no cell that already holds the value") {
                #expect(sent == step.all, values)
            }
        }
    }

    @Test(arguments: replayedPayeeCaseIDs)
    func replaysPayeeUndoCase(caseID: String) async throws {
        let cases = try OracleFixtureCases(domain: Self.payeeDomain, fileName: Self.payeeFileName, outputKey: "rows")
        let entry = try cases.entry(caseID)
        let actual = try await UndoOracleReplay.replayPayeeUndo(
            entry: entry,
            world: try Self.world(Self.payeeDomain, Self.payeeFileName)
        )
        let expected = try UndoOracleReplay.expectedPayeeUndo(entry)
        var comparison = OracleComparison()
        comparison.compare(expected: expected, actual: actual)
        let values = "\nexpected \(expected.canonical)\nactual \(actual.canonical)"
        let divergences = Self.payeeDivergences[caseID] ?? []
        let strict = comparison.mismatches.filter { mismatch in
            !divergences.contains { $0.covers(mismatch.path) }
        }
        #expect(strict.isEmpty, Comment(rawValue: OracleComparison.report(caseID, strict) + values))
        for divergence in divergences {
            let known = comparison.mismatches.filter { divergence.covers($0.path) }
            let report = Comment(rawValue: OracleComparison.report(caseID, known) + values)
            switch divergence.op {
            case "OP-98":
                withKnownIssue("OP-98: payee writes skip cells whose value does not change") {
                    #expect(known.isEmpty, report)
                }
            default:
                Issue.record("divergence \(divergence.op) has no known-issue wrapper")
            }
        }
    }

    /// A path prefix `p` as a pattern: `p` itself, or `p` followed by `.` or `[`. Anything outside a registered
    /// divergence's paths stays a strict failure.
    private static func prefix(_ path: String) -> String {
        "^\(path)($|[.\\[].*)"
    }

    private static let divergences: [String: [OracleKnownDivergence]] = [
        "move-dining-to-groceries": [OracleKnownDivergence(op: "OP-122", patterns: [prefix("undoWrites")])],
        "edit-to-transfer-uncategorized": [OracleKnownDivergence(op: "OP-285", patterns: ["^undoWrites$"])],
        "make-transfer-split-line": [OracleKnownDivergence(op: "OP-279", patterns: ["^undoWrites$"])],
        "make-transfer-deleted-category": [OracleKnownDivergence(op: "OP-279", patterns: ["^undoWrites$"])],
        "make-transfer-merged-category": [OracleKnownDivergence(op: "OP-279", patterns: ["^undoWrites$"])],
        "make-transfer-deleted-schedule": [OracleKnownDivergence(op: "OP-279", patterns: ["^undoWrites$"])],
        "make-transfer-uncategorized": [OracleKnownDivergence(op: "OP-279", patterns: ["^undoWrites$"])],
        "make-transfer-unmapped-category": [OracleKnownDivergence(op: "OP-279", patterns: ["^undoWrites$"])],
        // Rows 2 and 3 are the linked ones, `t-mixed-2` and `t-mixed-card`. `makeTransferSendsExactlyTheCellsThatChange`
        // checks both sides of each flag.
        "make-transfer-text-flags": [OracleKnownDivergence(op: "OP-279", patterns: [
            "^undoWrites$",
            #"^rowsAfterAction\.transactions\[2\]\.(cleared|reconciled)$"#,
            #"^rowsAfterAction\.transactions\[3\]\.cleared$"#,
        ])],
        // Actual also writes an empty row for the category without a template, so the row lists differ in
        // length.
        "template-overwrite-month-without-rows": [
            OracleKnownDivergence(op: "OP-128", patterns: [#"^rowsAfter(Action|Undo)\.zero_budgets$"#]),
            OracleKnownDivergence(op: "OP-181", patterns: [prefix("undoWrites")]),
        ],
    ]

    /// The cells Make Transfer and its undo change (OP-279). Undoing a merged category leaves its target,
    /// which the link already stored, and undoing '' or one without a mapping leaves the row without one.
    nonisolated private static let makeTransferCells: [String: (forward: Set<String>, undo: Set<String>)] = {
        let split: Set = [
            "t-mixed-2.category", "t-mixed-2.description", "t-mixed-2.transferred_id",
            "t-mixed-card.category", "t-mixed-card.description", "t-mixed-card.transferred_id",
        ]
        let links: Set = [
            "t-xfer.description", "t-xfer.transferred_id", "t-xfer-card.description", "t-xfer-card.transferred_id",
        ]
        let category = links.union(["t-xfer.category"])
        let schedule = category.union(["t-xfer.schedule"])
        return [
            "make-transfer-split-line": (split, split),
            "make-transfer-deleted-category": (category, category),
            "make-transfer-merged-category": (category, links),
            "make-transfer-deleted-schedule": (schedule, schedule),
            "make-transfer-uncategorized": (category, links),
            "make-transfer-unmapped-category": (category, links),
            "make-transfer-text-flags": (split, split),
        ]
    }()

    /// The linked rows' flags stored as text, with what Actual's link and its undo write over each.
    nonisolated private static let coercedFlags: [String: [String: (forward: OracleValue, undo: OracleValue)]] = [
        "make-transfer-text-flags": [
            "t-mixed-2.cleared": (.number(0), .string("yes")),
            "t-mixed-2.reconciled": (.number(0), .string("no")),
            "t-mixed-card.cleared": (.number(0), .string("true")),
        ],
    ]

    /// Actual's rows after the link, with the text flags it overwrote put back: the rows Actualist leaves.
    private static func keepingTextFlags(_ rows: OracleValue, caseID: String) -> OracleValue {
        guard let flags = coercedFlags[caseID], case .object(var tables) = rows,
              case .array(let transactions)? = tables["transactions"] else { return rows }
        tables["transactions"] = .array(transactions.map { row in
            guard case .object(var fields) = row, case .string(let id)? = fields["id"] else { return row }
            for (cell, values) in flags where cell.hasPrefix("\(id).") {
                let column = String(cell.dropFirst(id.count + 1))
                #expect(fields[column] == values.forward, "\(cell)")
                fields[column] = values.undo
            }
            return .object(fields)
        })
        return .object(tables)
    }

    /// Actual's raw messages for a Make Transfer case beside the stored cells before them. `ours` starts as
    /// exactly what Actualist should send.
    private static func audit(_ caseID: String, undo: Bool) throws -> MakeTransferWriteAudit {
        let entry = try OracleFixtureCases(domain: domain, fileName: fileName, outputKey: "rowsAfterUndo").entry(caseID)
        let cells = try #require(makeTransferCells[caseID])
        let rows = try #require(try OracleJSON.object(entry["input"], "input")["ids"] as? [String])
        let before = try OracleJSON.object(entry[undo ? "rowsAfterAction" : "rowsBefore"], "rows")
        let stored = try UndoReconcileOracleReplay.cells(transactions: before["transactions"], accounts: [Any]())
        let actual = try UndoReconcileOracleReplay.writes(OracleValue(json: entry[undo ? "undoMessages" : "messages"] ?? NSNull()))
        let changed = undo ? cells.undo : cells.forward
        return MakeTransferWriteAudit(
            rows: rows,
            changed: changed,
            coerced: (coercedFlags[caseID] ?? [:]).mapValues { undo ? $0.undo : $0.forward },
            stored: Dictionary(uniqueKeysWithValues: stored.flatMap { row, columns in
                columns.map { ("\(row).\($0.key)", $0.value) }
            }),
            actual: actual,
            ours: actual.filter { changed.contains(String($0.cell.dropFirst("transactions.".count))) }
        )
    }

    /// The raw messages of the link and of its undo, against Actual's, and every stored cell at each stage.
    @Test(arguments: makeTransferCells.keys.sorted())
    func makeTransferSendsExactlyTheCellsThatChange(caseID: String) async throws {
        let entry = try OracleFixtureCases(domain: Self.domain, fileName: Self.fileName, outputKey: "rowsAfterUndo").entry(caseID)
        let run = try await UndoOracleReplay.run(entry: entry, world: try Self.world(Self.domain, Self.fileName))
        #expect(run.outcome == "applied")
        for (undo, messages) in [(false, run.forward), (true, run.undone)] {
            var audit = try Self.audit(caseID, undo: undo)
            audit.ours = messages.map { message in
                MakeTransferWriteAudit.Write(
                    cell: "\(message.dataset).\(message.row).\(message.column)",
                    value: ReplayNormalizer.parse(message.serializedValue)
                )
            }
            #expect(audit.problems.isEmpty, "undo \(undo): \(audit.problems)")
            withKnownIssue("OP-279: Make Transfer and its undo send only the cells that change") {
                #expect(audit.ours.count == audit.actual.count)
            }
        }
        // No row is new here, so `sort_order` compares too.
        for (key, rows) in [
            ("rowsBefore", run.rowsBefore), ("rowsAfterAction", run.rowsAfterAction), ("rowsAfterUndo", run.rowsAfterUndo),
        ] {
            var expected = OracleWriteReplay.sortedRows(try OracleValue(json: entry[key] ?? NSNull()))
            if key == "rowsAfterAction" { expected = Self.keepingTextFlags(expected, caseID: caseID) }
            #expect(OracleWriteReplay.sortedRows(rows).field("transactions") == expected.field("transactions"), "\(key)")
        }
    }

    enum AuditChange: CaseIterable {
        case actualDropsACell, actualAddsACell, actualRepeatsACell, actualChangesAnOmittedSortOrder
        case actualDropsATextFlag, actualWritesAnotherFlag
        case oursDropsACell, oursRepeatsACell, oursSendsAnUnchangedCell, oursSendsAnotherValue
        case oursSendsATextFlag, oursWritesAnotherRowOfTheSplit
    }

    /// The audit accepts Actual's own list and none of these.
    @Test(arguments: AuditChange.allCases)
    func makeTransferAuditNoticesEveryChange(change: AuditChange) throws {
        var audit = try Self.audit("make-transfer-text-flags", undo: true)
        #expect(audit.problems.isEmpty, "\(audit.problems)")
        #expect(audit.actual.count == 40 && audit.ours.count == 6)
        let sortOrder = try #require(audit.actual.firstIndex { $0.cell == "transactions.t-mixed-2.sort_order" })
        let flag = try #require(audit.actual.firstIndex { $0.cell == "transactions.t-mixed-2.cleared" })
        switch change {
        case .actualDropsACell: audit.actual.remove(at: sortOrder)
        case .actualAddsACell: audit.actual.append(.init(cell: "transactions.t-mixed-2.pending", value: .null))
        case .actualRepeatsACell: audit.actual.append(audit.actual[sortOrder])
        case .actualChangesAnOmittedSortOrder:
            audit.actual[sortOrder] = .init(cell: audit.actual[sortOrder].cell, value: try OracleValue(json: -3))
        case .actualDropsATextFlag: audit.actual.remove(at: flag)
        case .actualWritesAnotherFlag: audit.actual[flag] = .init(cell: audit.actual[flag].cell, value: .number(1))
        case .oursDropsACell: audit.ours.removeLast()
        case .oursRepeatsACell: audit.ours.append(audit.ours[0])
        case .oursSendsAnUnchangedCell: audit.ours.append(audit.actual[sortOrder])
        case .oursSendsAnotherValue: audit.ours[0] = .init(cell: audit.ours[0].cell, value: .string("other"))
        case .oursSendsATextFlag: audit.ours.append(audit.actual[flag])
        case .oursWritesAnotherRowOfTheSplit:
            audit.ours.append(.init(cell: "transactions.t-mixed-1.cleared", value: .number(1)))
        }
        #expect(!audit.problems.isEmpty)
    }

    /// OP-278, by case and undo (from 0): the cells Actual's undo sends although they already hold the value.
    private static let omittedUndoWrites: [String: [Int: Set<String>]] = [
        "reconcile-adjustment-first-time": [0: account("acct-checking"), 1: checkingLock.union(parent("t-split"))],
        "reconcile-adjustment-after-earlier": [0: account("acct-checking"), 1: checkingLock],
        "reconcile-nothing-to-lock": [0: account("acct-checking")],
        "reconcile-exit-with-difference": [0: account("acct-checking")],
        "reconcile-twice": [
            0: account("acct-checking"), 3: account("acct-checking"), 4: checkingLock.union(parent("t-split")),
        ],
        "reconcile-both-transfer-accounts": [
            0: account("acct-card"),
            1: leg("t-xfer-card", other: "t-xfer").union(leg("t-mixed-card", other: "t-mixed-2")),
            2: account("acct-checking"),
            3: checkingLock.union(parent("t-split")),
        ],
        "reconcile-unlock-split": [0: parent("t-split")],
        "reconcile-edit-locked-then-again": [0: account("acct-checking")],
        "reconcile-edit-unlock-then-again": [0: account("acct-checking")],
    ]

    /// The locked transfers of the checking account: one plain, one a line of the split `t-mixed`.
    private static let checkingLock = leg("t-xfer", other: "t-xfer-card")
        .union(leg("t-mixed-2", other: "t-mixed-card")).union(parent("t-mixed"))

    /// `account-update` is sent the whole account.
    private static func account(_ id: String) -> Set<String> {
        ["accounts.\(id).name", "accounts.\(id).account_group_id"]
    }

    /// `removeTransfer` clears the link of every split parent.
    private static func parent(_ id: String) -> Set<String> {
        ["transactions.\(id).transferred_id"]
    }

    /// `updateTransfer` rewrites the other leg of a locked transfer, and `clearCategory` both categories.
    private static func leg(_ id: String, other: String) -> Set<String> {
        Set(["acct", "amount", "category", "description", "notes", "schedule"].map { "transactions.\(other).\($0)" })
            .union(["transactions.\(id).category"])
    }

    private static let payeeDivergences: [String: [OracleKnownDivergence]] = [
        "rename-unchanged": [OracleKnownDivergence(op: "OP-98", patterns: ["^(writes|outcome)$"])],
        "favorite-selection-mixed": [OracleKnownDivergence(op: "OP-98", patterns: [prefix("writes")])],
        "learn-selection-mixed": [OracleKnownDivergence(op: "OP-98", patterns: [prefix("writes")])],
    ]

    @Test func partitionsEveryUndoFixtureCase() throws {
        let manifest = try OracleManifest(domain: Self.domain, manifestName: "undo-manifest.json", fileName: Self.fileName)
        let cases = try OracleFixtureCases(domain: Self.domain, fileName: Self.fileName, outputKey: "rowsAfterUndo")
        let problems = manifest.partitionProblems(fixtureIDs: cases.ids, replayed: Self.replayedCaseIDs + Self.reconcileCaseIDs)
        #expect(problems.isEmpty, Comment(rawValue: problems.joined(separator: "; ")))
    }

    /// The undo manifest's `payeeUndo` lists the Payees cases it replays and the ones it does not, with
    /// reasons; together they must cover the Payees manifest's cases and match this suite's list.
    @Test func partitionsEveryPayeeFixtureCase() throws {
        let payeeManifest = try OracleManifest(
            domain: Self.payeeDomain,
            manifestName: "payees-manifest.json",
            fileName: Self.payeeFileName
        )
        let payeeCases = try OracleFixtureCases(domain: Self.payeeDomain, fileName: Self.payeeFileName, outputKey: "rows")
        let manifestURL = try ParityOraclePin.fixtureURL(Self.domain).appending(path: "undo-manifest.json")
        let root = try OracleJSON.object(OracleJSONFileCache.jsonObject(at: manifestURL), "undo-manifest.json")
        let listed = try OracleJSON.object(root["payeeUndo"], "payeeUndo")
        let manifestReplayed = listed["replayed"] as? [String] ?? []
        let omitted = try OracleJSON.objects(listed["oracleOnly"], "payeeUndo.oracleOnly")
        let omittedReasons = try Dictionary(uniqueKeysWithValues: omitted.map {
            (try OracleJSON.string($0, "id"), try OracleJSON.string($0, "reason"))
        })

        var problems = payeeManifest.partitionProblems(fixtureIDs: payeeCases.ids, replayed: manifestReplayed + Array(omittedReasons.keys))
        if manifestReplayed != Self.replayedPayeeCaseIDs {
            problems.append("the manifest's replayed payee ids differ from this suite's list")
        }
        for (id, reason) in omittedReasons where reason.trimmingCharacters(in: .whitespaces).isEmpty {
            problems.append("omitted payee case \(id) has no reason")
        }
        #expect(problems.isEmpty, Comment(rawValue: problems.joined(separator: "; ")))
    }

    /// The fixture's top-level `world`: the rows every case starts from.
    private static func world(_ domain: String, _ fileName: String) throws -> [String: Any] {
        let url = try ParityOraclePin.fixtureURL(domain).appending(path: fileName)
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw OracleReplayError.missingFixture(url.path)
        }
        let root = try OracleJSON.object(OracleJSONFileCache.jsonObject(at: url), fileName)
        return try OracleJSON.object(root["world"], "world")
    }
}
