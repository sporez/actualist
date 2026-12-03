import SwiftUI

/// The rounded search field at the top of a picker sheet: a magnifying glass,
/// the text field and a button that clears the text. The picker owns the text
/// and what a search does; pass `isFocused` when the picker raises the keyboard
/// on appear.
struct PickerSearchField: View {
    @Environment(\.actualistDensity) private var density
    let prompt: String
    @Binding var text: String
    var isFocused: FocusState<Bool>.Binding?

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(ActualistTheme.secondaryText)

            textField

            if !text.isEmpty {
                Button {
                    text = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(ActualistTheme.secondaryText)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(ActualistTheme.control, in: Capsule())
    }

    @ViewBuilder
    private var textField: some View {
        let field = TextField(prompt, text: $text)
            .textInputAutocapitalization(.words)
            .font(ActualistTypography.rowTitle(for: density))
            .foregroundStyle(ActualistTheme.primaryText)
        if let isFocused {
            field.focused(isFocused)
        } else {
            field
        }
    }
}
