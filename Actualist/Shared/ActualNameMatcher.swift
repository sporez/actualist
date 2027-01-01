import Foundation

/// Actual's `contains` and `matches` tests on a note, or on an account, payee or category name.
struct ActualNameMatcher {
    enum Test {
        /// `UNICODE_LIKE('%text%', NORMALISE(name))` (shared/unicodeLike.ts): case and accents are
        /// ignored, `%` is any text on one line, `?` any one character, and a backslash makes the next of
        /// those literal.
        case containing(String)
        /// `REGEXP(pattern, name)`: case sensitive, and an invalid pattern matches nothing.
        case pattern(String)
    }

    /// Nil for an invalid pattern.
    private let expression: ActualRegularExpression?
    private let normalises: Bool

    init(_ test: Test) {
        let compiler = ActualRegularExpression.Compiler()
        switch test {
        case .containing(let text):
            normalises = true
            expression = compiler.expression(
                Self.likeExpression(ActualTextOperand.unescaped(text).actualNormalised), ignoringCase: true
            )
        case .pattern(let pattern):
            normalises = false
            expression = compiler.expression(pattern)
        }
    }

    func matches(_ name: String) -> Bool {
        expression?.matches(normalises ? name.actualNormalised : name) ?? false
    }

    /// `likePatternToRegex`. The surrounding `%` need no expression: the match is not anchored.
    private static func likeExpression(_ pattern: String) -> String {
        var expression = String.UnicodeScalarView()
        func append(literal scalar: Unicode.Scalar) {
            if ".*+^${}()|[]\\?".unicodeScalars.contains(scalar) { expression.append("\\") }
            expression.append(scalar)
        }
        var scalars = Substring(pattern).unicodeScalars
        while let scalar = scalars.popFirst() {
            switch scalar {
            case "\\":
                if let next = scalars.first, "%?\\".unicodeScalars.contains(next) {
                    append(literal: scalars.removeFirst())
                } else {
                    append(literal: scalar)
                }
            case "%": expression.append(contentsOf: ".*".unicodeScalars)
            case "?": expression.append(".")
            default: append(literal: scalar)
            }
        }
        return String(expression)
    }
}
