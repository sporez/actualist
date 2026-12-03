import SwiftUI

/// The one-line summary of a transaction on a review card: title and context on
/// the leading side, the amount (and an optional status) on the trailing side.
/// When the row does not fit, the amount drops under the title.
struct ReviewTransactionLine: View {
    /// How loud the title is. A card that already carries its own heading
    /// (the merge input card) quiets the title to caption size.
    enum TitleStyle {
        case standard
        case quiet
    }

    let title: String
    let context: String
    let amount: String
    /// A short note under the context, such as the transaction's memo.
    var note: String? = nil
    var status: String? = nil
    var statusColor: Color = ActualistTheme.secondaryText
    var titleStyle: TitleStyle = .standard

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                identity
                Spacer(minLength: 8)
                amountColumn(alignment: .trailing)
            }
            VStack(alignment: .leading, spacing: 8) {
                identity
                amountColumn(alignment: .leading)
            }
        }
    }

    private var identity: some View {
        VStack(alignment: .leading, spacing: 3) {
            switch titleStyle {
            case .standard:
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(ActualistTheme.primaryText)
            case .quiet:
                Text(title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(ActualistTheme.secondaryText)
            }
            Text(context)
                .font(.caption)
                .foregroundStyle(ActualistTheme.secondaryText)
            if let note {
                Text(note)
                    .font(.caption)
                    .foregroundStyle(ActualistTheme.secondaryText)
                    .lineLimit(2)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func amountColumn(alignment: HorizontalAlignment) -> some View {
        VStack(alignment: alignment, spacing: 3) {
            Text(amount)
                .font(.subheadline.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(ActualistTheme.primaryText)
                .multilineTextAlignment(.trailing)
            if let status {
                Text(status)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(statusColor)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}
