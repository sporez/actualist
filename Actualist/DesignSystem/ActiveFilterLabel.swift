import SwiftUI

/// The label of a content screen's active-filter button: what is filtering, and that it opens.
/// The button around it supplies the glass.
struct ActiveFilterLabel: View {
    let systemImage: String
    let title: String

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: systemImage)
            Text(title)
                .lineLimit(2)
            Image(systemName: "chevron.down")
                .font(.caption.weight(.bold))
        }
        .font(.subheadline.weight(.semibold))
        .foregroundStyle(ActualistTheme.primaryText)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
    }
}
