import JavaScriptCore

/// Actual's `REGEXP(pattern, text)` (packages/loot-core/src/platform/server/sqlite/regexp.ts): JavaScript's
/// own `new RegExp(pattern).test(text)`. `NSRegularExpression` differs in what `.`, `$`, `\w`, `\d`, `\b` and
/// `[` match and in which patterns it accepts.
///
/// The one script is fixed. A pattern and the text reach it as arguments, so neither runs as code.
struct ActualRegularExpression {
    private static let script = """
        (function (pattern, flags) {
            try { return new RegExp(pattern, flags); } catch { return null; }
        })
        """

    /// Compiles patterns for one caller. Creating one costs a few milliseconds, a pattern next to nothing.
    final class Compiler {
        private let compile = JSContext()?.evaluateScript(ActualRegularExpression.script)

        /// Nil for a pattern JavaScript refuses, which matches nothing.
        func expression(_ pattern: String, ignoringCase: Bool = false) -> ActualRegularExpression? {
            guard let expression = compile?.call(withArguments: [pattern, ignoringCase ? "i" : ""]),
                  !expression.isNull, !expression.isUndefined else { return nil }
            return ActualRegularExpression(expression: expression)
        }
    }

    private let expression: JSValue

    func matches(_ text: String) -> Bool {
        expression.invokeMethod("test", withArguments: [text])?.toBool() ?? false
    }
}
