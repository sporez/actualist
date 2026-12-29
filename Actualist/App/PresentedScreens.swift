import UIKit

/// What the active window presents, as UIKit sees it. Every SwiftUI sheet,
/// popover, confirmation dialog, alert and full-screen cover is a presented
/// view controller, so a host that must not cover one asks here instead of
/// waiting for SwiftUI, which drops a presentation it cannot make and never
/// retries it.
@MainActor
enum PresentedScreens {
    enum Reading: Equatable {
        /// No window is in the foreground, so nothing should be presented.
        case unavailable(reason: String)
        /// The view controllers presented over the window's root, bottom
        /// first. Empty when the root shell presents nothing.
        case presented([String])

        /// How many presentations are up: 0 for the root shell, 1 when only
        /// the Settings cover is. Nil when no window is in the foreground.
        var depth: Int? {
            if case .presented(let names) = self { names.count } else { nil }
        }
    }

    static func current() -> Reading {
        guard let scene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .first(where: { $0.activationState == .foregroundActive }) else {
            return .unavailable(reason: "the app is not in the foreground")
        }
        return current(in: scene)
    }

    /// What one window presents, whether or not it is in the foreground, for a
    /// caller that checks that itself.
    static func current(in scene: UIWindowScene) -> Reading {
        guard let root = scene.keyWindow?.rootViewController else {
            return .unavailable(reason: "no key window")
        }
        var names: [String] = []
        var presented = root.presentedViewController
        while let controller = presented {
            names.append(String(describing: type(of: controller)))
            presented = controller.presentedViewController
        }
        return .presented(names)
    }
}
