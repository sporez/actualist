import SwiftUI

/// A message card on a review sheet: a symbol and a sentence on the opaque
/// review surface. `tone` picks the status colour; a sheet whose neighbours use
/// a different type size passes its own `font`.
struct ReviewSheetNotice: View {
    enum Tone {
        case secondary
        case warning
        case danger

        var color: Color {
            switch self {
            case .secondary: ActualistTheme.secondaryText
            case .warning: ActualistTheme.warning
            case .danger: ActualistTheme.danger
            }
        }
    }

    let message: String
    let symbol: String
    var tone: Tone = .secondary
    var font: Font = .subheadline
    var padding: CGFloat = 14

    var body: some View {
        Label(message, systemImage: symbol)
            .font(font)
            .foregroundStyle(tone.color)
            .fixedSize(horizontal: false, vertical: true)
            .actualistReviewCard(padding: padding)
    }
}

/// The small secondary explanation under a review sheet's cards. With a
/// symbol it reads as a label; without one it is plain text.
struct ReviewSheetFootnote: View {
    let text: String
    var symbol: String? = nil

    init(_ text: String, symbol: String? = nil) {
        self.text = text
        self.symbol = symbol
    }

    var body: some View {
        Group {
            if let symbol {
                Label(text, systemImage: symbol)
            } else {
                Text(text)
            }
        }
        .font(.footnote)
        .foregroundStyle(ActualistTheme.secondaryText)
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// The content of a "X Not Posted/Changed/Converted" sheet: a title, the
/// reason in a danger notice and a footnote saying nothing was saved, with a
/// single Close action in the bottom bar.
struct ReviewSheetFailure: View {
    let title: String
    let message: String
    let footnote: String
    let onClose: () -> Void

    var body: some View {
        ReviewSheetContent {
            ReviewSheetHeader(title: title)
            ReviewSheetNotice(message: message, symbol: "xmark.circle.fill", tone: .danger)
            ReviewSheetFootnote(footnote)
        }
        .reviewSheetBottomBar {
            ReviewSheetPrimaryButton(action: onClose) {
                Text("Close")
            }
        }
    }
}
