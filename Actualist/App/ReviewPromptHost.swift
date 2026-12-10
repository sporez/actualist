import StoreKit
import SwiftUI
import UIKit

/// Makes the rating request `ReviewPromptCoordinator` marks, after the screen
/// that reported the success has settled. A sheet, popover or dialog still on
/// screen skips the request; the next success tries again.
struct ReviewPromptHost: ViewModifier {
    static let settleDelay: Duration = .seconds(2)

    let coordinator: ReviewPromptCoordinator
    @Environment(\.requestReview) private var requestReview

    func body(content: Content) -> some View {
        content.task(id: coordinator.requestRevision) {
            guard coordinator.isRequestPending else { return }
            do {
                try await Task.sleep(for: Self.settleDelay)
            } catch {
                return
            }
            guard Self.isForegroundWithoutPresentation(), coordinator.beginRequest() else { return }
            requestReview()
        }
    }

    /// The active window presents nothing. Every SwiftUI sheet, popover,
    /// confirmation dialog and alert is a presented view controller.
    private static func isForegroundWithoutPresentation() -> Bool {
        let window = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive }?
            .keyWindow
        guard let root = window?.rootViewController else { return false }
        return root.presentedViewController == nil
    }
}

extension View {
    func reviewPromptHost(_ coordinator: ReviewPromptCoordinator) -> some View {
        modifier(ReviewPromptHost(coordinator: coordinator))
    }
}
