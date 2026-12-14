import StoreKit
import SwiftUI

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
    /// window presents nothing.
    private static func busyReason() -> String? {
        switch PresentedScreens.current() {
        case .unavailable(let reason): reason
        case .presented(let names): names.first.map { "\($0) is on screen" }
        }
    }
}

extension View {
    func reviewPromptHost(_ coordinator: ReviewPromptCoordinator) -> some View {
        modifier(ReviewPromptHost(coordinator: coordinator))
    }
}
