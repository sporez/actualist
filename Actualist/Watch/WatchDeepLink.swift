import Foundation

/// Where a complication or control opens the watch app.
enum WatchDeepLink: Equatable, Sendable {
    case log
    case page(WatchPage)
    case category(id: String)

    private static let host = "watch"

    var url: URL {
        var components = URLComponents()
        components.scheme = AppInstallationIdentity.current.urlScheme
        components.host = Self.host
        switch self {
        case .log: components.path = "/log"
        case .page(let page): components.path = "/page/\(page.rawValue)"
        case .category(let id):
            components.path = "/category"
            components.queryItems = [URLQueryItem(name: "id", value: id)]
        }
        return components.url!
    }

    init?(_ url: URL) {
        guard url.scheme == AppInstallationIdentity.current.urlScheme, url.host() == Self.host else { return nil }
        let parts = url.path().split(separator: "/").map(String.init)
        switch parts.first {
        case "log" where parts.count == 1:
            self = .log
        case "page" where parts.count == 2:
            guard let page = WatchPage(rawValue: parts[1]) else { return nil }
            self = .page(page)
        case "category" where parts.count == 1:
            let id = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "id" }?.value
            guard let id, !id.isEmpty else { return nil }
            self = .category(id: id)
        default:
            return nil
        }
    }
}

/// The watch app's pages, in the order the Digital Crown turns them.
enum WatchPage: String, CaseIterable, Codable, Sendable {
    case overview
    case budget
    case spending
    case accounts
}
