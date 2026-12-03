import Testing
@testable import Actualist

struct CountedNounTests {
    @Test func singularOnlyForExactlyOne() {
        #expect(CountedNoun.text(1, "transaction") == "1 transaction")
        #expect(CountedNoun.text(0, "transaction") == "0 transactions")
        #expect(CountedNoun.text(2, "transaction") == "2 transactions")
        #expect(CountedNoun.text(-1, "transaction") == "-1 transactions")
    }

    @Test func irregularPluralIsUsed() {
        #expect(CountedNoun.text(1, "match", plural: "matches") == "1 match")
        #expect(CountedNoun.text(3, "category", plural: "categories") == "3 categories")
    }

    @Test func nounAloneFollowsTheCount() {
        #expect(CountedNoun.noun(for: 1, "entry", plural: "entries") == "entry")
        #expect(CountedNoun.noun(for: 0, "entry", plural: "entries") == "entries")
    }
}
