import SwiftUI
import WidgetKit

@main
struct ActualistWatchApp: App {
    @Environment(\.scenePhase) private var scenePhase
    @State private var client: WatchClient
    @State private var navigation = WatchNavigation()
    private let link: WatchSessionLink

    init() {
        let link = WatchSessionLink()
        self.link = link
        let client = WatchClient(files: .live, link: link) { WidgetCenter.shared.reloadAllTimelines() }
        _client = State(initialValue: client)
        #if DEBUG
        if WatchPreviewLaunch.isRequested {
            client.show(WatchPreviewLaunch.state)
            return
        }
        #endif
        client.activate()
    }

    var body: some Scene {
        WindowGroup {
            WatchRootView()
                .environment(client)
                .environment(navigation)
                .environment(\.watchPalette, client.state?.theme.palette ?? ActualistThemeOption.actualPurple.palette)
                .onChange(of: WatchLogRequest.shared.isPending, initial: true) {
                    if WatchLogRequest.shared.take() { navigation.open(.log) }
                }
                .onOpenURL { url in
                    if let link = WatchDeepLink(url) { navigation.open(link) }
                }
                #if DEBUG
                .task { WatchPreviewLaunch.apply(to: navigation) }
                .transformEnvironment(\.dynamicTypeSize) { $0 = WatchPreviewLaunch.textSize ?? $0 }
                #endif
        }
        .onChange(of: scenePhase, initial: true) { _, phase in
            client.isActive = phase == .active
            if phase == .active { Task { await client.refresh() } }
        }
        .backgroundTask(.watchConnectivity) {
            await link.finishPendingDeliveries()
        }
    }
}
