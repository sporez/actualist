import SwiftUI

/// The pill colors of an amount's tone. A balance that carries only its sign
/// uses `AmountTone(signOf:)`; the Budget screen's goal-aware tone can also
/// be `.caution`.
extension AmountTone {
    var pillBackground: Color {
        switch self {
        case .negative: ActualistTheme.danger
        case .zero: ActualistTheme.neutral
        case .positive: ActualistTheme.positive
        case .caution: ActualistTheme.warning
        }
    }

    var pillForeground: Color {
        switch self {
        case .negative: ActualistTheme.dangerForeground
        case .zero: ActualistTheme.neutralForeground
        case .positive: ActualistTheme.positiveForeground
        case .caution: ActualistTheme.warningForeground
        }
    }
}
