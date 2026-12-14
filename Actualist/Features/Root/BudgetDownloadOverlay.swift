import SwiftUI

/// Covers the screen while the budget downloads again, because an edit made
/// now would be lost. Cancel puts the old copy back; the cover stays until it
/// is open.
struct BudgetDownloadOverlay: View {
    let isCancelling: Bool
    let onCancel: () -> Void

    var body: some View {
        ZStack {
            ActualistTheme.background
                .ignoresSafeArea()
            VStack(spacing: 20) {
                ProgressView()
                    .controlSize(.large)
                Text("Downloading Budget…")
                    .font(.headline)
                    .foregroundStyle(ActualistTheme.primaryText)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                ReviewSheetSecondaryButton(action: onCancel)
                    .disabled(isCancelling)
                    .accessibilityIdentifier("budget-download-cancel")
            }
            .padding(24)
            .frame(maxWidth: 420)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .accessibilityIdentifier("budget-download-overlay")
    }
}
