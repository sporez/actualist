#if DEBUG
import SwiftUI

/// Launch arguments that show the made-up budget without a phone, for screenshots.
/// `-actualist-watch-sample` turns it on. `-actualist-watch-open` picks a page, a category ID,
/// `log`, or a point inside the log screen: `log-payee`, `log-review`, `log-saved`, `log-waiting`.
@MainActor
enum WatchPreviewLaunch {
    static var isRequested: Bool { ProcessInfo.processInfo.arguments.contains("-actualist-watch-sample") }

    /// `-actualist-watch-theme` takes a theme's stored name, such as `emberAmber`.
    static var state: WatchBudgetState {
        let theme = UserDefaults.standard.string(forKey: "actualist-watch-theme").flatMap(ActualistThemeOption.init)
        let sample = WatchBudgetState.sample()
        return WatchBudgetState(order: sample.order, sentAt: sample.sentAt, theme: theme ?? sample.theme, budget: sample.budget)
    }

    /// `-actualist-watch-text` counts text sizes from the smallest, 0 to 11. The watch
    /// simulator cannot change its own.
    static var textSize: DynamicTypeSize? {
        guard isRequested, let index = UserDefaults.standard.string(forKey: "actualist-watch-text").flatMap(Int.init),
              DynamicTypeSize.allCases.indices.contains(index) else { return nil }
        return DynamicTypeSize.allCases[index]
    }

    static func apply(to navigation: WatchNavigation) {
        guard isRequested, let target = UserDefaults.standard.string(forKey: "actualist-watch-open") else { return }
        if target.hasPrefix("log") {
            navigation.open(.log)
        } else if let page = WatchPage(rawValue: target) {
            navigation.open(.page(page))
        } else {
            navigation.open(.category(id: target))
        }
    }

    static func apply(to model: LogModel) {
        guard isRequested, let target = UserDefaults.standard.string(forKey: "actualist-watch-open") else { return }
        guard target.hasPrefix("log-") else { return }
        [1, 2, 5, 0].forEach { model.draft.append(digit: $0) }
        model.finishAmount()
        guard target != "log-payee" else { return }
        model.choose(payee: model.options.payees.first)
        switch target {
        case "log-category": model.path.append(.category)
        case "log-account": model.path.append(.account)
        case "log-saved": model.finish(.saved(categoryName: "Groceries"))
        case "log-waiting": model.finish(.waiting)
        default: break
        }
    }
}
#endif
