import Testing
@testable import Actualist

/// `CategoryLearningSQL.probableCategory` is Actual's `getProbableCategory`: a payee's latest
/// categories, newest first, to the category its rule should set.
struct CategoryLearningWinnerTests {
    struct Example: Sendable, CustomTestStringConvertible {
        let testDescription: String
        let newestFirst: [String?]
        let winner: String?

        init(_ testDescription: String, _ newestFirst: [String?], _ winner: String?) {
            self.testDescription = testDescription
            self.newestFirst = newestFirst
            self.winner = winner
        }
    }

    private static let examples = [
        Example("no rows", [], nil),
        Example("three of one category", ["food", "food", "food"], "food"),
        Example("two is below the threshold", ["food", "food", "fun"], nil),
        Example("a later category with three replaces the newest", ["fun", "food", "fun", "food", "food"], "food"),
        Example("the newest keeps a tie", ["fun", "food", "fun", "food", "fun", "food"], "fun"),
        Example("uncategorized rows below the newest are not counted", ["food", nil, "food", nil, "food"], "food"),
        // The quirk: the newest row seeds the winner without a count, and no count exceeds that.
        Example("an uncategorized newest row learns nothing", [nil, "food", "food", "food", "food"], nil),
        Example("an empty category on the newest row is uncategorized", ["", "food", "food", "food"], nil),
        Example("empty categories never win", ["food", "", "", ""], nil),
    ]

    @Test(arguments: examples)
    func picksActualsProbableCategory(example: Example) {
        #expect(CategoryLearningSQL.probableCategory(in: example.newestFirst) == example.winner)
    }
}
