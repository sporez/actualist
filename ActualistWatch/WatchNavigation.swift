import Observation

enum WatchRoute: Hashable {
    case category(id: String)
    case pending
}

/// Which page, detail and log screen are showing.
@MainActor
@Observable
final class WatchNavigation {
    struct LogPresentation: Identifiable {
        let id = 0
        var categoryID: String?
    }

    var page = WatchPage.overview
    var path: [WatchRoute] = []
    var log: LogPresentation?

    func open(_ link: WatchDeepLink) {
        switch link {
        case .log:
            log = LogPresentation()
        case .page(let page):
            log = nil
            path = []
            self.page = page
        case .category(let id):
            log = nil
            page = .budget
            path = [.category(id: id)]
        }
    }
}
