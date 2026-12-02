import Foundation

/// The text stored in `rules.conditions` and `rules.actions` for a rule
/// Actualist writes: sorted keys and unescaped slashes, so the same rule
/// always produces the same cell.
enum RuleStoredJSON {
    static func text(_ value: some Encodable) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try encoder.encode(value), as: UTF8.self)
    }
}
