import SwiftUI

extension View {
    /// Presents a system alert or confirmation dialog from a clear layer that carries the primary
    /// text tint, so its non-destructive buttons read neutral instead of in the screen's accent.
    /// A `.tint` placed on an alert's own buttons is ignored; only the presenting view's environment counts.
    /// Putting the presentation in a background layer leaves the screen's own accent controls alone.
    func neutralPresentationTint<Presentation: View>(
        @ViewBuilder _ presentation: (Color) -> Presentation
    ) -> some View {
        background {
            presentation(Color.clear)
                .tint(ActualistTheme.primaryText)
        }
    }
}
