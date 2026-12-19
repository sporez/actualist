import SwiftUI

struct AccountsView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.actualistDensity) private var density
    @Environment(\.budgetCurrency) private var currency
    @Environment(\.bankSyncScreenSource) private var bankSyncSource
    @State private var viewModel = AccountsViewModel()
    @State private var expandedSections: Set<AccountListLayout.Kind> = [.budget, .offBudget]
    @State private var noteTarget: ActualNoteTarget?
    @State private var lifecycleCoordinator = AccountLifecycleCoordinator()

    private var sections: [AccountListLayout.Section] {
        _ = viewModel.contentRevision
        guard let budgetID = appState.settings.selectedBudgetID else {
            return []
        }
        return viewModel.sections(
            displays: appState.accountRepository.accountDisplays(budgetID: budgetID),
            groups: appState.accountRepository.accountGroups(budgetID: budgetID),
            preferredIDs: appState.settings.accountOrderByBudgetID[budgetID] ?? []
        )
    }

    private var accounts: [AccountDisplay] {
        sections.flatMap(\.accounts)
    }

    private var groups: [ActualAccountGroup] {
        guard let budgetID = appState.settings.selectedBudgetID else {
            return []
        }
        return appState.accountRepository.accountGroups(budgetID: budgetID)
    }

    var body: some View {
        NavigationStack(path: accountNavigationPath) {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    ForEach(sections) { section in
                        accountSection(section)
                    }

                    if viewModel.isLoading && accounts.isEmpty {
                        AccountsLoadingView()
                            .padding(.vertical, 48)
                    }

                    if !viewModel.isLoading && accounts.isEmpty && viewModel.errorMessage == nil {
                        AccountsEmptyView()
                            .padding(.vertical, 48)
                    }

                    if let errorMessage = viewModel.errorMessage {
                        Text(errorMessage)
                            .font(ActualistTypography.rowTitle(for: density))
                            .foregroundStyle(ActualistTheme.danger)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 28)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background(ActualistTheme.background)
            .navigationTitle("Accounts")
            .sampleValuesSubtitle()
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        viewModel.presentCreateGroup()
                    } label: {
                        Image(systemName: "folder.badge.plus")
                    }
                    .font(.body.weight(.semibold))
                    .controlSize(.small)
                    .accessibilityLabel("New Group")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        viewModel.isAddAccountPresented = true
                    } label: {
                        Image(systemName: "plus")
                    }
                    .actualistToolbarGlassButton()
                    .accessibilityLabel("Add Account")
                }
            }
            .navigationDestination(for: ActualAccount.self) { account in
                AccountTransactionsView(account: account)
                    .id(account.id)
            }
            .task {
                await loadLocal()
                applyShortcutRoute()
            }
            .refreshable { await refresh() }
            .onAppear { applyShortcutRoute() }
            .onChange(of: appState.routeCoordinator.pendingRoute) {
                applyShortcutRoute()
            }
            .onChange(of: appState.dataRevision(of: AccountsViewModel.followedCaches)) {
                Task {
                    await viewModel.followChange(
                        budgetID: appState.settings.selectedBudgetID,
                        hasCachedAccounts: !accounts.isEmpty,
                        repository: appState.accountRepository
                    )
                }
                applyShortcutRoute()
            }
            .onChange(of: appState.settings.selectedBudgetID) {
                noteTarget = nil
            }
            .sheet(item: $noteTarget) { target in
                if let budgetID = appState.settings.selectedBudgetID {
                    EntityNotesView(
                        target: target,
                        budgetID: budgetID,
                        isPrivacyModeEnabled: appState.settings.randomizedDisplayValuesEnabled,
                        repository: appState.localFirstStore.entityNotes,
                        onSaved: {
                            Task { await loadLocal() }
                        }
                    )
                    .appSwitcherPrivacyProtected(using: appState)
                }
            }
            .sheet(isPresented: $viewModel.isAddAccountPresented) {
                AddAccountSheet(viewModel: viewModel.addAccountViewModel)
            }
            .sheet(isPresented: $viewModel.isGroupEditorPresented) {
                AccountGroupEditorSheet(
                    title: viewModel.groupEditor?.title ?? "Group",
                    name: $viewModel.groupEditorName,
                    errorMessage: viewModel.errorMessage,
                    isSubmitting: viewModel.isSubmitting,
                    canSubmit: viewModel.canSubmitGroupEditor,
                    onCancel: {
                        viewModel.isGroupEditorPresented = false
                    },
                    onSubmit: {
                        let saved = await viewModel.submitGroupEditor(
                            budgetID: appState.settings.selectedBudgetID,
                            repository: appState.accountRepository
                        )
                        if saved { ActualistHaptics.success() }
                        return saved
                    }
                )
            }
            .modifier(AccountLifecyclePresentationHost(coordinator: lifecycleCoordinator))
        }
    }

    private var deleteReviewBinding: Binding<AccountsViewModel.DeleteReview?> {
        Binding(
            get: { viewModel.deleteReview },
            set: { viewModel.deleteReview = $0 }
        )
    }

    private var deleteDialogTitle: String {
        guard let name = viewModel.deleteReview?.group.name else {
            return "Delete Group"
        }
        return "Delete \(name)?"
    }

    private var deleteDialogMessage: String {
        let names = viewModel.deleteReview?.memberNames ?? []
        if names.isEmpty {
            return "This group has no accounts."
        }
        return "\(ListFormatter.localizedString(byJoining: names)) will become ungrouped."
    }

    private func moveAccount(_ row: AccountDisplay, toGroupID groupID: String?) {
        Task {
            await viewModel.moveAccount(
                row,
                toGroupID: groupID,
                budgetID: appState.settings.selectedBudgetID,
                repository: appState.accountRepository
            )
        }
    }

    private func destinationGroups(for row: AccountDisplay) -> [ActualAccountGroup] {
        groups.filter { $0.id != row.account.accountGroupId }
    }

    private var accountNavigationPath: Binding<[ActualAccount]> {
        Binding {
            appState.accountNavigationPath
        } set: { path in
            appState.accountNavigationPath = path
        }
    }

    private func applyShortcutRoute() {
        guard let account = AppRouteApplication.account(
            from: appState.routeCoordinator.pendingRoute,
            in: accounts.map(\.account)
        ) else {
            return
        }
        appState.accountNavigationPath = [account]
        _ = appState.routeCoordinator.consume()
    }

    @ViewBuilder
    private func accountSection(_ section: AccountListLayout.Section) -> some View {
        if !section.accounts.isEmpty {
            let isExpanded = expandedSections.contains(section.kind)

            VStack(alignment: .leading, spacing: 10) {
                Button {
                    withAnimation(.smooth(duration: 0.2)) {
                        if isExpanded {
                            expandedSections.remove(section.kind)
                        } else {
                            expandedSections.insert(section.kind)
                        }
                    }
                } label: {
                    HStack {
                        Image(systemName: "chevron.down")
                            .rotationEffect(.degrees(isExpanded ? 0 : -90))
                        Text(
                            sectionTitle(
                                section.kind.title,
                                count: section.accounts.count,
                                isExpanded: isExpanded
                            )
                        )
                            .font(ActualistTypography.sectionTitle(for: density))
                        Spacer()
                        Text(section.totalText(
                            currency: currency,
                            privacyEnabled: appState.settings.randomizedDisplayValuesEnabled
                        ))
                            .font(ActualistTypography.rowValue(for: density))
                            .foregroundStyle(ActualistTheme.secondaryText)
                    }
                    .foregroundStyle(ActualistTheme.primaryText)
                }
                .buttonStyle(.plain)

                if isExpanded {
                    if section.showsGroupHeaders {
                        VStack(alignment: .leading, spacing: 12) {
                            ForEach(section.buckets) { bucket in
                                accountBucket(bucket)
                            }
                        }
                    } else {
                        accountCard(section.accounts)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func accountBucket(_ bucket: AccountListLayout.Bucket) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if let group = bucket.group {
                groupHeader(group)
            }
            if bucket.accounts.isEmpty {
                if let group = bucket.group {
                    Menu {
                        ForEach(accounts.filter { $0.account.accountGroupId != group.id }) { row in
                            Button(row.account.name) {
                                moveAccount(row, toGroupID: group.id)
                            }
                        }
                    } label: {
                        Text("Add Account")
                            .font(ActualistTypography.rowLabel(for: density))
                            .foregroundStyle(ActualistTheme.accent)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 12)
                    }
                    .buttonStyle(.plain)
                    .background(ActualistTheme.surface, in: RoundedRectangle(cornerRadius: ActualistTheme.Radius.panel, style: .continuous))
                }
            } else {
                accountCard(bucket.accounts)
            }
        }
    }

    private func groupHeader(_ group: ActualAccountGroup) -> some View {
        HStack {
            Text(group.name)
                .font(ActualistTypography.rowLabel(for: density))
                .foregroundStyle(ActualistTheme.secondaryText)
            Spacer()
            Menu {
                groupManagementMenu(group)
            } label: {
                Image(systemName: "ellipsis")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(ActualistTheme.secondaryText)
                    .frame(width: 32, height: 32)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Group actions")
        }
        .padding(.horizontal, 4)
        .contextMenu {
            groupManagementMenu(group)
        }
        .confirmationDialog(
            deleteDialogTitle,
            isPresented: deleteReviewBinding.isPresented(matching: group.id),
            titleVisibility: .visible
        ) {
            Button("Delete Group", role: .destructive) {
                Task {
                    await viewModel.confirmDelete(
                        group,
                        budgetID: appState.settings.selectedBudgetID,
                        repository: appState.accountRepository
                    )
                }
            }
            Button("Cancel", role: .cancel) {
                viewModel.cancelDelete()
            }
        } message: {
            Text(deleteDialogMessage)
        }
    }

    @ViewBuilder
    private func groupManagementMenu(_ group: ActualAccountGroup) -> some View {
        Button("Rename") {
            viewModel.presentRename(group)
        }
        if groups.first?.id != group.id {
            Button("Move Up") {
                Task {
                    await viewModel.moveGroupUp(
                        group,
                        groups: groups,
                        budgetID: appState.settings.selectedBudgetID,
                        repository: appState.accountRepository
                    )
                }
            }
        }
        if groups.last?.id != group.id {
            Button("Move Down") {
                Task {
                    await viewModel.moveGroupDown(
                        group,
                        groups: groups,
                        budgetID: appState.settings.selectedBudgetID,
                        repository: appState.accountRepository
                    )
                }
            }
        }
        Button("Delete", role: .destructive) {
            viewModel.presentDelete(group, displays: accounts)
        }
    }

    private func accountCard(_ rows: [AccountDisplay]) -> some View {
        let wallet = appState.settings.selectedBudgetID.flatMap { budgetID in
            bankSyncSource.walletRepository(appState: appState, budgetID: budgetID).cachedLinks(budgetID: budgetID)
        }
        return VStack(spacing: 0) {
            ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                NavigationLink(value: row.account) {
                    AccountRow(
                        row: row,
                        bankSyncState: viewModel.syncState(for: row.account, wallet: wallet),
                        isPrivacyModeEnabled: appState.settings.randomizedDisplayValuesEnabled,
                        showsBottomSeparator: index < rows.count - 1
                    )
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("account-row-\(row.account.id)")
                .contextMenu {
                    accountActionsMenu(row)
                }
            }
        }
        .background(ActualistTheme.surface, in: RoundedRectangle(cornerRadius: ActualistTheme.Radius.panel, style: .continuous))
    }

    private func hasGroupActions(for row: AccountDisplay) -> Bool {
        !destinationGroups(for: row).isEmpty || row.account.accountGroupId != nil
    }

    @ViewBuilder
    private func accountActionsMenu(_ row: AccountDisplay) -> some View {
        AccountLifecycleMenu(accountID: row.account.id, coordinator: lifecycleCoordinator)

        Button {
            noteTarget = ActualNoteTarget.account(
                id: row.account.id,
                title: row.account.name
            )
        } label: {
            Label("Notes", systemImage: "note.text")
        }

        if hasGroupActions(for: row) {
            accountGroupMenu(row)
        }
    }

    @ViewBuilder
    private func accountGroupMenu(_ row: AccountDisplay) -> some View {
        let destinations = destinationGroups(for: row)
        if !destinations.isEmpty {
            Menu("Move to Group") {
                ForEach(destinations) { group in
                    Button(group.name) {
                        moveAccount(row, toGroupID: group.id)
                    }
                }
            }
        }
        if row.account.accountGroupId != nil {
            Button("Remove from Group") {
                moveAccount(row, toGroupID: nil)
            }
        }
    }

    private func sectionTitle(_ title: String, count: Int, isExpanded: Bool) -> String {
        isExpanded ? title : "\(title) (\(count))"
    }

    private func loadLocal() async {
        await viewModel.loadLocal(
            budgetID: appState.settings.selectedBudgetID,
            hasCachedAccounts: !accounts.isEmpty,
            repository: appState.accountRepository
        )
    }

    private func refresh() async {
        await viewModel.refresh(
            budgetID: appState.settings.selectedBudgetID,
            hasCachedAccounts: !accounts.isEmpty,
            repository: appState.accountRepository,
            sync: {
                guard let budgetID = appState.settings.selectedBudgetID else {
                    return
                }
                _ = await appState.refreshLocalFirstData(budgetID: budgetID, force: true)
            }
        )
    }
}

private struct AccountsLoadingView: View {
    @Environment(\.actualistDensity) private var density

    var body: some View {
        VStack(spacing: 10) {
            ProgressView()
            Text("Loading accounts")
                .font(ActualistTypography.rowTitle(for: density))
        }
        .foregroundStyle(ActualistTheme.secondaryText)
        .frame(maxWidth: .infinity, alignment: .center)
    }
}

private struct AccountsEmptyView: View {
    @Environment(\.actualistDensity) private var density

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "building.columns")
                .font(.title2.weight(.semibold))
                .foregroundStyle(ActualistTheme.accent)
            Text("No accounts yet")
                .font(ActualistTypography.rowTitle(for: density))
                .foregroundStyle(ActualistTheme.primaryText)
            Text("Tap + to add your first account.")
                .font(ActualistTypography.rowLabel(for: density))
                .foregroundStyle(ActualistTheme.secondaryText)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, alignment: .center)
    }
}

struct AccountRow: View {
    @Environment(\.actualistDensity) private var density
    @Environment(\.budgetCurrency) private var currency

    let row: AccountDisplay
    let bankSyncState: ActualBankSyncState?
    let isPrivacyModeEnabled: Bool
    let showsBottomSeparator: Bool

    init(
        row: AccountDisplay,
        bankSyncState: ActualBankSyncState?,
        isPrivacyModeEnabled: Bool = false,
        showsBottomSeparator: Bool = true
    ) {
        self.row = row
        self.bankSyncState = bankSyncState
        self.isPrivacyModeEnabled = isPrivacyModeEnabled
        self.showsBottomSeparator = showsBottomSeparator
    }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: row.account.offbudget ? "tray.full.fill" : "banknote.fill")
                .font(.body.weight(.semibold))
                .foregroundStyle(ActualistTheme.accent)
                .frame(width: density.iconSize, height: density.iconSize)
                .background(ActualistTheme.elevatedSurface, in: Circle())

            HStack(spacing: 8) {
                if let bankSyncState {
                    Circle()
                        .fill(bankSyncColor(bankSyncState))
                        .frame(width: 8, height: 8)
                        .accessibilityHidden(true)
                }

                Text(accountName)
                    .font(ActualistTypography.rowTitle(for: density))
                    .foregroundStyle(ActualistTheme.primaryText)
                    .lineLimit(1)

                if row.hasUserNote {
                    Image(systemName: "note.text")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(ActualistTheme.secondaryText)
                        .accessibilityHidden(true)
                }
            }

            Spacer()

            Text(balanceText)
                .font(ActualistTypography.rowValue(for: density))
                .foregroundStyle(balanceColor)

            Image(systemName: "chevron.right")
                .foregroundStyle(ActualistTheme.secondaryText)
        }
        .padding(.horizontal, density.rowHorizontalPadding)
        .padding(.vertical, density.accountRowVerticalPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel)
        .overlay(alignment: .bottom) {
            if showsBottomSeparator {
                Rectangle()
                    .fill(ActualistTheme.separator)
                    .frame(height: 1)
                    .padding(.leading, density.iconSize + density.rowHorizontalPadding + 12)
            }
        }
    }

    private var accountName: String {
        guard isPrivacyModeEnabled else {
            return row.account.name
        }

        return PrivacyDisplay.sampleName(for: .account, id: row.account.id)
    }

    private var balanceText: String {
        AccountListLayout.balanceText(row, currency: currency, privacyEnabled: isPrivacyModeEnabled)
    }

    private var balanceColor: Color {
        switch AmountTone(signOf: row.balance ?? 0) {
        case .positive, .caution: ActualistTheme.positive
        case .zero: ActualistTheme.secondaryText
        case .negative: ActualistTheme.danger
        }
    }

    private func bankSyncColor(_ state: ActualBankSyncState) -> Color {
        switch state {
        case .healthy:
            ActualistTheme.positive
        case .pending:
            ActualistTheme.warning
        case .failed:
            ActualistTheme.danger
        }
    }

    private var bankSyncAccessibilityText: String? {
        switch bankSyncState {
        case .healthy:
            "Bank sync healthy"
        case .pending:
            "Bank sync pending"
        case .failed:
            "Bank sync failed"
        case nil:
            nil
        }
    }

    private var accessibilityLabel: String {
        [accountName, balanceText, row.hasUserNote ? "Has note" : nil, bankSyncAccessibilityText]
            .compactMap { $0 }
            .joined(separator: ", ")
    }
}
