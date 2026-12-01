import SwiftUI

/// The search field above a transaction feed. Its trailing button clears an
/// active search and keeps the field focused, or closes the bar when there is
/// nothing to clear. The feed owns the text and what a search does.
struct AccountTransactionsSearchBar: View {
    @Environment(\.actualistDensity) private var density
    @Binding var text: String
    let isFocused: FocusState<Bool>.Binding
    let isSearchActive: Bool
    let onClear: () -> Void
    let onClose: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .font(.body.weight(.semibold))
                .foregroundStyle(ActualistTheme.secondaryText)
                .accessibilityHidden(true)

            TextField("Search Transactions", text: $text)
                .focused(isFocused)
                // Focus once the field is in the hierarchy, so opening the bar needs no scheduling.
                .task { isFocused.wrappedValue = true }
                .font(ActualistTypography.body(for: density))
                .foregroundStyle(ActualistTheme.primaryText)
                .tint(ActualistTheme.accent)
                .submitLabel(.search)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()

            Button {
                if isSearchActive {
                    onClear()
                    isFocused.wrappedValue = true
                } else {
                    onClose()
                }
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(ActualistTheme.secondaryText)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isSearchActive ? "Clear Search" : "Close Search")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(ActualistTheme.control, in: Capsule())
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 2)
    }
}
