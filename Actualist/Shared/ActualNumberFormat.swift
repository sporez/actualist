import Foundation

/// Actual's synced `numberFormat` preference for digit grouping and decimals.
enum ActualNumberFormat: String, CaseIterable, Hashable, Sendable {
    case commaDot = "comma-dot"
    case dotComma = "dot-comma"
    case spaceComma = "space-comma"
    case apostropheDot = "apostrophe-dot"
    case commaDotIn = "comma-dot-in"

    /// An absent or unknown value reads as `comma-dot`, as in Actual's `parseNumberFormat`.
    init(preference: String?) {
        self = preference.flatMap(Self.init(rawValue:)) ?? .commaDot
    }

    var displayLocale: Locale {
        let identifier = switch self {
        case .commaDot: "en-US"
        case .dotComma: "de-DE"
        case .spaceComma: "fr-FR"
        case .apostropheDot: "de-CH"
        case .commaDotIn: "en-IN"
        }
        return Locale(identifier: identifier)
    }

    var thousandsSeparator: Character {
        switch self {
        case .commaDot, .commaDotIn: ","
        case .dotComma: "."
        case .spaceComma: "\u{202F}"
        case .apostropheDot: "\u{2019}"
        }
    }

    var decimalSeparator: Character {
        switch self {
        case .commaDot, .apostropheDot, .commaDotIn: "."
        case .dotComma, .spaceComma: ","
        }
    }
}
