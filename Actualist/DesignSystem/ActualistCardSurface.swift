import SwiftUI

/// The opaque rounded card surface: `ActualistTheme.surface` in a
/// `Radius.card` rounded rectangle. It adds no padding or frame, so a caller
/// that lays its own content out (a list of rows inside one card) uses it
/// directly, and `actualistReviewCard` adds padding on top of it.
struct ActualistCardSurface: ViewModifier {
    var bordered = true
    var clipsContent = false

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: ActualistTheme.Radius.card, style: .continuous)
    }

    @ViewBuilder
    func body(content: Content) -> some View {
        let card = content
            .background(ActualistTheme.surface, in: shape)
            .overlay {
                if bordered {
                    shape.strokeBorder(ActualistTheme.separator, lineWidth: 1)
                }
            }
        if clipsContent {
            card.clipShape(shape)
        } else {
            card
        }
    }
}

extension View {
    /// - Parameters:
    ///   - bordered: draws the 1 pt separator stroke around the card.
    ///   - clipsContent: clips the content to the card shape, for rows that
    ///     draw their own background up to the card's edge.
    func actualistCardSurface(bordered: Bool = true, clipsContent: Bool = false) -> some View {
        modifier(ActualistCardSurface(bordered: bordered, clipsContent: clipsContent))
    }
}
