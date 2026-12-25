import SwiftUI

struct WatchRootView: View {
    @Environment(WatchClient.self) private var client
    @Environment(WatchNavigation.self) private var navigation
    @Environment(\.watchPalette) private var palette

    var body: some View {
        @Bindable var navigation = navigation
        NavigationStack(path: $navigation.path) {
            Group {
                if let budget = client.state?.budget {
                    WatchPagesView(budget: budget)
                } else {
                    WatchWelcomeView()
                }
            }
            .navigationDestination(for: WatchRoute.self) { route in
                switch route {
                case .category(let id): CategoryDetailView(categoryID: id)
                case .pending: PendingEntriesView()
                }
            }
        }
        .tint(palette.accent)
        .foregroundStyle(palette.primaryText)
        .sheet(item: $navigation.log) { presentation in
            LogView(categoryID: presentation.categoryID)
                .presentationBackground { WatchBackdrop() }
        }
    }
}

private struct WatchPagesView: View {
    @Environment(WatchNavigation.self) private var navigation
    @Environment(\.watchPalette) private var palette
    let budget: WatchBudget

    var body: some View {
        @Bindable var navigation = navigation
        TabView(selection: $navigation.page) {
            ForEach(WatchPage.allCases, id: \.self) { page in
                Group {
                    switch page {
                    case .overview: OverviewPage(budget: budget)
                    case .budget: BudgetPage(budget: budget)
                    case .spending: SpendingPage(budget: budget)
                    case .accounts: AccountsPage(budget: budget)
                    }
                }
                .containerBackground(for: .tabView) { WatchBackdrop() }
                .tag(page)
            }
        }
        .tabViewStyle(.verticalPage)
        // The page dots would otherwise stay on top of the log screen.
        .scrollIndicators(navigation.log == nil ? .automatic : .never)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button {
                    navigation.log = .init()
                } label: {
                    Image(systemName: "plus")
                }
                .accessibilityLabel("Log Transaction")
            }
        }
    }
}

/// Before the phone has sent a budget, and after it says none is open.
private struct WatchWelcomeView: View {
    @Environment(WatchClient.self) private var client
    @Environment(\.watchPalette) private var palette

    var body: some View {
        ScrollView {
            VStack(spacing: 8) {
                EnvelopeView()
                    .frame(width: 92, height: 82)
                Text("Actualist")
                    .font(.system(.title3, design: .rounded, weight: .bold))
                Text("Open Actualist on your iPhone and choose a budget to see it here.")
                    .font(.footnote)
                    .foregroundStyle(palette.secondaryText)
                    .multilineTextAlignment(.center)
                PendingEntriesLink()
            }
            .padding(.horizontal, 6)
        }
        .containerBackground(for: .navigation) { WatchBackdrop() }
    }
}
