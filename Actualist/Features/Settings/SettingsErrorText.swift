import SwiftUI

/// A failure message shown as a row of a Settings-style list, in the danger
/// colour with the shared row chrome. Pass `font` when the surrounding rows use
/// the density-scaled row title instead of the footnote.
struct SettingsErrorText: View {
    let message: String
    var font: Font = .footnote

    var body: some View {
        Text(message)
            .font(font)
            .foregroundStyle(ActualistTheme.danger)
            .settingsRowChrome()
    }
}
