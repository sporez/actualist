import Foundation

extension String {
    /// JavaScript's `toLowerCase`, which Actual lowercases with. Unlike `lowercased()` it knows the sigma
    /// that ends a Greek word.
    var actualLowercased: String { (self as NSString).lowercased }

    /// Actual's `getNormalisedString` (packages/loot-core/src/shared/normalisation.ts):
    /// lowercased, ł ø ß œ folded to l o ss oe, decomposed, diacritics removed. Never trimmed.
    var actualNormalised: String {
        let folded = actualLowercased
            .replacingOccurrences(of: "ł", with: "l", options: .literal)
            .replacingOccurrences(of: "ø", with: "o", options: .literal)
            .replacingOccurrences(of: "ß", with: "ss", options: .literal)
            .replacingOccurrences(of: "œ", with: "oe", options: .literal)
        var result = String.UnicodeScalarView()
        for scalar in folded.decomposedStringWithCanonicalMapping.unicodeScalars
        where !scalar.properties.isDiacritic {
            result.append(scalar)
        }
        return String(result)
    }
}
