import Foundation
import GRDB
import Testing
@testable import Actualist

/// `CategoryLearningSQL.ruleWrites` picks the rules learning rewrites or adds, as Actual's
/// `getIsSetterRules` and `getOneOfSetterRules` do, except that a payee "is not" rule never counts.
struct CategoryLearningRuleSelectionTests {
    struct Excluded: Sendable, CustomTestStringConvertible {
        let testDescription: String
        let rule: ManagedRule
    }

    private static let excluded = [
        Excluded(testDescription: "a pre-stage rule", rule: rule(stage: "pre")),
        Excluded(testDescription: "a post-stage rule", rule: rule(stage: "post")),
        Excluded(testDescription: "an unknown stage", rule: rule(stage: "cleanup")),
        Excluded(testDescription: "a second action after the category", rule: rule(actions: [
            categoryAction("fun"), RuleAction(operation: "set", field: "notes", value: .string("cafe")),
        ])),
        Excluded(testDescription: "a second action before the category", rule: rule(actions: [
            RuleAction(operation: "set", field: "notes", value: .string("cafe")), categoryAction("fun"),
        ])),
        Excluded(testDescription: "a second condition", rule: rule(conditions: [
            payeeCondition("is", .string("cafe")), RuleCondition(field: "amount", operation: "lt", value: .number(0)),
        ])),
        Excluded(testDescription: "a rule for another payee", rule: rule(conditions: [
            payeeCondition("is", .string("shop")),
        ])),
        Excluded(testDescription: "an is-not rule", rule: rule(conditions: [payeeCondition("isNot", .string("cafe"))])),
        Excluded(testDescription: "a one-of rule with another category", rule: oneOf(["cafe"], category: "fun")),
        Excluded(testDescription: "a one-of rule without the payee", rule: oneOf(["shop"], category: "food")),
        Excluded(testDescription: "a pre-stage one-of rule", rule: oneOf(["cafe"], category: "food", stage: "pre")),
    ]

    @Test(arguments: excluded)
    func aRuleOfAnotherShapeIsLeftAloneAndAPayeeRuleIsAdded(example: Excluded) throws {
        let writes = Self.writes([example.rule])

        #expect(writes.map(\.ruleID) == [nil])
        let added = try #require(writes.first?.draft)
        #expect(added.stage == .normal)
        #expect(added.conditions.map(\.operation) == ["is"])
        #expect(added.conditions.map(\.value) == [.string("cafe")])
        #expect(added.actions.map(\.value) == [.string("food")])
    }

    @Test func aRuleActualistCannotRoundTripIsNoSetter() {
        let unreadable = ManagedRule(
            id: "unreadable", draft: nil, rawStage: nil,
            rawConditionsJSON: "[]", rawActionsJSON: "[]", payeeIDs: ["cafe"], isCompletedScheduleRule: false
        )
        #expect(Self.writes([unreadable]).map(\.ruleID) == [nil])
    }

    @Test func everySetterWithAnotherCategoryIsRewritten() {
        let writes = Self.writes([
            Self.rule("a"),
            Self.rule("b", actions: [Self.categoryAction("food")]),
            Self.rule("c", actions: [Self.categoryAction(nil)]),
        ])

        #expect(writes.map(\.ruleID) == ["a", "c"])
        #expect(writes.allSatisfy { $0.draft.actions.map(\.value) == [.string("food")] })
    }

    @Test func aRewriteTypesBothPartsAndKeepsTheRestOfTheRule() throws {
        let stored = Self.rule(
            join: .or,
            conditions: [RuleCondition(field: "payee", operation: "is", value: .string("cafe"))],
            actions: [RuleAction(operation: "set", field: "category", value: .string("fun"), options: [:])]
        )

        let draft = try #require(Self.writes([stored]).first?.draft)

        #expect(draft.stage == .normal)
        #expect(draft.conditionsJoin == .or)
        #expect(try RuleStoredJSON.text(draft.conditions)
            == #"[{"field":"description","op":"is","type":"id","value":"cafe"}]"#)
        #expect(try RuleStoredJSON.text(draft.actions)
            == #"[{"field":"category","op":"set","options":{},"type":"id","value":"food"}]"#)
    }

    @Test func aSetterOfACategoryMergedIntoTheWinnerIsNotRewritten() {
        let writes = Self.writes(
            [Self.rule(actions: [Self.categoryAction("old-food")])],
            categoryTargets: ["old-food": "food"]
        )
        #expect(writes.isEmpty)
    }

    @Test(arguments: ["food", "old-food"])
    func aOneOfRuleFilingThePayeeUnderTheWinnerAddsNothing(storedCategory: String) {
        let writes = Self.writes(
            [Self.oneOf(["shop", "cafe"], category: storedCategory)],
            categoryTargets: ["old-food": "food"]
        )
        #expect(writes.isEmpty)
    }

    @Test func aSetterIsRewrittenEvenBesideAOneOfRuleFilingThePayee() {
        let writes = Self.writes([Self.rule("is-rule"), Self.oneOf(["cafe"], category: "food")])
        #expect(writes.map(\.ruleID) == ["is-rule"])
    }

    @Test func anIsNotRuleBesideAOneOfRuleFilingThePayeeWritesNothing() {
        let writes = Self.writes([
            Self.rule("is-not", conditions: [Self.payeeCondition("isNot", .string("cafe"))]),
            Self.oneOf(["cafe"], category: "food"),
        ])
        #expect(writes.isEmpty)
    }

    private static func writes(
        _ rules: [ManagedRule],
        categoryTargets: [String: String] = [:]
    ) -> [CategoryLearningSQL.RuleWrite] {
        CategoryLearningSQL.ruleWrites(
            payeeID: "cafe", categoryID: "food", rules: rules, categoryTargets: categoryTargets
        )
    }

    private static func payeeCondition(_ operation: String, _ value: RuleJSONValue) -> RuleCondition {
        RuleCondition(field: "description", operation: operation, value: value, type: "id")
    }

    private static func categoryAction(_ category: String?) -> RuleAction {
        RuleAction(operation: "set", field: "category", value: category.map(RuleJSONValue.string) ?? .null, type: "id")
    }

    private static func oneOf(_ payees: [String], category: String, stage: String? = nil) -> ManagedRule {
        rule(
            "one-of",
            stage: stage,
            conditions: [payeeCondition("oneOf", .array(payees.map(RuleJSONValue.string)))],
            actions: [categoryAction(category)]
        )
    }

    /// A rule as `RuleSQL.fetchRules` reads it; by default "payee is cafe" setting `fun`.
    private static func rule(
        _ id: String = "rule",
        stage: String? = nil,
        join: RuleConditionJoin = .and,
        conditions: [RuleCondition]? = nil,
        actions: [RuleAction]? = nil
    ) -> ManagedRule {
        ManagedRule(
            id: id,
            draft: RuleDraft(
                stage: stage.flatMap(RuleStage.init(rawValue:)) ?? .normal,
                conditionsJoin: join,
                conditions: conditions ?? [payeeCondition("is", .string("cafe"))],
                actions: actions ?? [categoryAction("fun")]
            ),
            rawStage: stage,
            rawConditionsJSON: "[]",
            rawActionsJSON: "[]",
            payeeIDs: ["cafe"],
            isCompletedScheduleRule: false
        )
    }
}

/// The same selection through a store write, over the stored rule cells.
@MainActor
struct CategoryLearningRuleSelectionStoreTests {
    private let support = LocalFirstActualStoreTests()

    private struct StoredRule: Equatable {
        let id: String
        let stage: String?
        let join: String?
        let conditions: String
        let actions: String
    }

    /// Two groceries rows of the coffee payee and an uncategorized third.
    private func fixtureSQL(rules: String) -> String {
        """
        CREATE TABLE preferences (id TEXT PRIMARY KEY, value TEXT, tombstone INTEGER);
        CREATE TABLE rules (
            id TEXT PRIMARY KEY, stage TEXT, conditions TEXT, actions TEXT,
            conditions_op TEXT DEFAULT 'and', tombstone INTEGER DEFAULT 0
        );
        ALTER TABLE payees ADD COLUMN learn_categories INTEGER DEFAULT 1;
        INSERT INTO transactions
            (id, acct, date, amount, category, tombstone, description, notes, cleared, is_parent)
        VALUES ('hist-1', 'savings', 20260301, -900, 'groceries', 0, 'coffee', NULL, 1, 0),
               ('hist-2', 'savings', 20260302, -800, 'groceries', 0, 'coffee', NULL, 1, 0),
               ('target', 'savings', 20260305, -700, NULL, 0, 'coffee', NULL, 0, 0);
        INSERT INTO rules (id, stage, conditions, actions) VALUES \(rules);
        """
    }

    private func categorizeTarget(
        rules: String
    ) async throws -> (rules: [StoredRule], writtenRuleIDs: Set<String>) {
        let bundle = try await support.makeOpenedWritableStoreBundle(additionalFixtureSQL: fixtureSQL(rules: rules))
        let target = try #require(
            try await bundle.store.transactions.fetchTransaction(budgetID: "group-1", id: "target")
        )
        _ = try await bundle.store.transactions.categorizeTransactionAndRefresh(
            target, categoryID: "groceries", budgetID: "group-1", didUpdate: {}
        )
        let databaseURL = try bundle.fileManager.databaseURL(fileID: "file-1")
        let stored = try await DatabaseQueue(path: databaseURL.path).read { db in
            try Row.fetchAll(db, sql: "SELECT id, stage, conditions_op, conditions, actions FROM rules ORDER BY id")
                .map { row in
                    StoredRule(
                        id: row["id"], stage: row["stage"], join: row["conditions_op"],
                        conditions: row["conditions"], actions: row["actions"]
                    )
                }
        }
        let written = try support.storedCRDTMessages(at: databaseURL).filter { $0.dataset == "rules" }.map(\.row)
        return (stored, Set(written))
    }

    @Test func anIsNotRuleKeepsItsStoredCellsAndAPayeeRuleIsAdded() async throws {
        let conditions = #"[{"op":"isNot","field":"description","value":"coffee"}]"#
        let actions = #"[{"op":"set","field":"category","value":"dining"}]"#

        let result = try await categorizeTarget(rules: "('is-not', NULL, '\(conditions)', '\(actions)')")

        let kept = try #require(result.rules.first { $0.id == "is-not" })
        #expect(kept == StoredRule(id: "is-not", stage: nil, join: "and", conditions: conditions, actions: actions))
        #expect(!result.writtenRuleIDs.contains("is-not"))
        let added = try #require(result.rules.first { $0.id != "is-not" })
        #expect(result.rules.count == 2)
        #expect(result.writtenRuleIDs == [added.id])
        #expect(added.stage == nil)
        #expect(added.conditions == #"[{"field":"description","op":"is","type":"id","value":"coffee"}]"#)
        #expect(added.actions == #"[{"field":"category","op":"set","type":"id","value":"groceries"}]"#)
    }

    @Test func aOneOfRuleOnAMergedPayeeAndCategoryAddsNothing() async throws {
        let result = try await categorizeTarget(rules: """
            ('one-of', NULL, '[{"op":"oneOf","field":"description","value":["old-coffee"],"type":"id"}]',
             '[{"op":"set","field":"category","value":"old-groceries","type":"id"}]');
            INSERT INTO payee_mapping VALUES ('old-coffee', 'coffee');
            INSERT INTO category_mapping VALUES ('old-groceries', 'groceries')
            """)

        #expect(result.rules.map(\.id) == ["one-of"])
        #expect(result.writtenRuleIDs.isEmpty)
    }
}
