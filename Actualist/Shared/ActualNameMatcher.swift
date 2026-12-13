import Foundation

/// Actual's `contains` and `matches` tests on an account, payee or category name.
struct ActualNameMatcher {
    enum Test {
        /// `UNICODE_LIKE('%text%', NORMALISE(name))` (shared/unicodeLike.ts): case and accents are
        /// ignored, `%` is any text, `?` any one character, and a backslash makes the next of those literal.
        case containing(String)
        /// `REGEXP(pattern, name)`: case sensitive, and an invalid pattern matches nothing.
        case pattern(String)
    }

    /// Nil for an invalid pattern. `NSRegularExpression` rejects the empty pattern, which matches
    /// any name in JavaScript.
    private let expression: NSRegularExpression?
    private let matchesEverything: Bool
    private let normalises: Bool

    init(_ test: Test) {
        switch test {
        case .containing(let text):
            matchesEverything = text.isEmpty
            normalises = true
            expression = try? NSRegularExpression(
                pattern: Self.likeExpression(text.actualNormalised), options: .caseInsensitive
            )
        case .pattern(let pattern):
            matchesEverything = pattern.isEmpty
            normalises = false
            expression = RuleRegexCache.expression(for: pattern)
        }
    }

    func matches(_ name: String) -> Bool {
        if matchesEverything { return true }
        let text = normalises ? name.actualNormalised : name
        return expression?.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    /// The surrounding `%` need no expression: the match is not anchored.
    private static func likeExpression(_ pattern: String) -> String {
        var expression = ""
        var characters = Substring(pattern)
        while let character = characters.popFirst() {
            switch character {
            case "\\" where characters.first.map({ "%?\\".contains($0) }) == true:
                expression += NSRegularExpression.escapedPattern(for: String(characters.removeFirst()))
            case "%": expression += ".*"
            case "?": expression += "."
            default: expression += NSRegularExpression.escapedPattern(for: String(character))
            }
        }
        return expression
    }
}
