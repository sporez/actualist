import SwiftUI

/// A label on the leading edge and its value on the trailing edge, sized by
/// the current row density. `ReviewSummaryRow` is the variant with a symbol
/// tile; this one is for plain figures inside a card.
struct LabeledValueRow: View {
    @Environment(\.actualistDensity) private var density

    let label: String
    let value: String
    var valueColor: Color = ActualistTheme.primaryText

    var body: some View {
        HStack(spacing: 12) {
            Text(label)
                .font(ActualistTypography.body(for: density))
                .foregroundStyle(ActualistTheme.secondaryText)
            Spacer()
            Text(value)
                .font(ActualistTypography.rowValue(for: density))
                .foregroundStyle(valueColor)
        }
        .padding(.vertical, 10)
    }
}
