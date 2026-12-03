import Foundation

/// A count with its noun in the right number: "1 transaction", "3 transactions".
///
/// The count prints with plain interpolation, so a caller that must group digits
/// or follow a locale formats the count itself and uses `noun(for:)`.
enum CountedNoun {
    /// `"<count> <noun>"`, singular only when the count is exactly 1. Pass
    /// `plural` when adding "s" is wrong ("entry" → "entries").
    static func text(_ count: Int, _ singular: String, plural: String? = nil) -> String {
        "\(count) \(noun(for: count, singular, plural: plural))"
    }

    /// The noun alone, for a sentence that places the count itself.
    static func noun(for count: Int, _ singular: String, plural: String? = nil) -> String {
        count == 1 ? singular : (plural ?? singular + "s")
    }
}
