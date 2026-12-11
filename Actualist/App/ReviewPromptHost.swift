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
                coordinator.recordSkippedRequest("the wait was cancelled")
                return
            }
            if let busy = Self.busyReason() {
                coordinator.recordSkippedRequest(busy)
                return
            }
            guard coordinator.beginRequest() else { return }
            requestReview()
        }
    }

    /// Why the screen cannot take the prompt now, or nil when the active
    /// window presents nothing. Every SwiftUI sheet, popover, confirmation
    /// dialog and alert is a presented view controller.
    private static func busyReason() -> String? {
        guard let scene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .first(where: { $0.activationState == .foregroundActive }) else {
            return "the app is not in the foreground"
        }
        guard let root = scene.keyWindow?.rootViewController else { return "no key window" }
        if let presented = root.presentedViewController {
            return "\(type(of: presented)) is on screen"
        }
        return nil
    }
}

extension View {
    func reviewPromptHost(_ coordinator: ReviewPromptCoordinator) -> some View {
        modifier(ReviewPromptHost(coordinator: coordinator))
    }
}
