import CryptoKit
import Foundation
import Testing
@testable import Actualist

/// The small owners that replaced repeated literals: name ordering, hex
/// bytes and a rule's stored JSON text.
struct LiteralOwnerTests {
    @Test func namedTablesOrderBySortOrderThenNameWhenTheColumnExists() {
        #expect(ActualSortOrder.byName(columns: ["id", "name", "sort_order"]) == "sort_order, lower(name)")
        #expect(ActualSortOrder.byName(columns: ["id", "name"]) == "lower(name)")
    }

    @Test func bytesAndDigestsReadAsLowercaseHex() {
        #expect([0x00, 0x0f, 0xa0, 0xff].hexString == "000fa0ff")
        #expect(SHA256.hash(data: Data("abc".utf8)).hexString
            == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    }

    @Test func ruleJSONSortsKeysAndKeepsSlashes() throws {
        struct Condition: Encodable {
            let value: String
            let field: String
        }
        #expect(try RuleStoredJSON.text([Condition(value: "a/b", field: "notes")])
            == #"[{"field":"notes","value":"a/b"}]"#)
    }
}
