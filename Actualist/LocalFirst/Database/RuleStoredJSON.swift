import Foundation

/// The text stored in `rules.conditions`, `rules.actions` and
/// `transaction_filters.conditions` for what Actualist writes: sorted keys and
/// unescaped slashes, so the same conditions always produce the same cell.
enum RuleStoredJSON {
    static func text(_ value: some Encodable) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try encoder.encode(value), as: UTF8.self)
    }
}
