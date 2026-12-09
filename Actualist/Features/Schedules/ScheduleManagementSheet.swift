import SwiftUI

struct ScheduleManagementSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Bindable var coordinator: ScheduleManagementCoordinator
    let mutationRepository: any ScheduleMutationRepositoryProtocol
    let currency: BudgetCurrency

    var body: some View {
        Group {
            switch coordinator.state {
            case .idle:
                ContentUnavailableView("Schedule", systemImage: "calendar")
            case .loading(let title):
                ProgressView(title).frame(maxWidth: .infinity, maxHeight: .infinity)
            case .editing(let session):
                ScheduleEditorView(
                    coordinator: coordinator,
                    session: session,
                    mutationRepository: mutationRepository,
                    currency: currency
                )
            case .reviewingAction(let review):
                actionReview(review)
            case .submitting(let title):
                ProgressView(title).frame(maxWidth: .infinity, maxHeight: .infinity)
            case .failed(let message):
                failure(message)
            }
        }
        .background(ActualistTheme.background)
        .frame(idealWidth: 580)
        .reviewSheetDetents([.large])
        .presentationSizing(.page.fitted(horizontal: true, vertical: false))
        .presentationBackground(ActualistTheme.background)
        .interactiveDismissDisabled(coordinator.isSubmitting)
    }

    @ViewBuilder
    private func actionReview(_ review: ScheduleActionReview) -> some View {
        ReviewSheetContent {
            ReviewSheetHeader(
                title: review.action.title,
                subtitle: review.isPrivacyModeEnabled ? "Schedule" : (review.detail.name ?? "Schedule")
            )
            VStack(spacing: 10) {
                ReviewSummaryRow(title: "Amount", value: SchedulePresentation.amountLabel(
                    review.detail.amount,
                    currency: review.currency,
                    privacyEnabled: review.isPrivacyModeEnabled,
                    seed: "schedule-\(review.detail.id)"
                ), symbol: "dollarsign.circle")
                ReviewSummaryRow(
                    title: "Account",
                    value: review.isPrivacyModeEnabled
                        ? "Selected account"
                        : (review.detail.account.name ?? "Unavailable account"),
                    symbol: "building.columns"
                )
                ReviewSummaryRow(title: "Next date", value: SchedulePresentation.dateLabel(review.detail.effectiveNextDate), symbol: "calendar")
            }
            .actualistReviewCard(padding: 12)
            ReviewSheetFootnote(actionExplanation(review.action))
        }
        .accessibilityIdentifier("schedule-action-review")
        .reviewSheetBottomBar {
            ReviewSheetSecondaryButton { coordinator.cancel() }
                .accessibilityIdentifier("schedule-action-cancel")
            ReviewSheetPrimaryButton(
                role: review.action == .delete ? .destructive : nil,
                tint: review.action == .delete ? ActualistTheme.danger : ActualistTheme.accent
            ) {
                coordinator.confirmAction(mutationRepository: mutationRepository)
            } label: {
                Text(review.action.title)
            }
            .accessibilityIdentifier("schedule-action-confirm")
        }
    }

    private func failure(_ message: String) -> some View {
        ReviewSheetFailure(
            title: "Schedule Not Changed",
            message: message,
            footnote: "Nothing was saved. Reopen the schedule and try again.",
            onClose: close
        )
    }

    private func actionExplanation(_ action: ScheduleManagementAction) -> String {
        switch action {
        case .delete: "This permanently removes the schedule from the budget. Past transactions are not changed."
        case .skip: "The next scheduled date will advance by one occurrence. No transaction will be posted."
        case .complete: "This one-time schedule will be marked completed. No transaction will be posted."
        }
    }

    private func close() {
        coordinator.cancel()
        dismiss()
    }

}

struct ScheduleEditorView: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Bindable var coordinator: ScheduleManagementCoordinator
    let session: ScheduleEditorSession
    let mutationRepository: any ScheduleMutationRepositoryProtocol
    @State private var isPayeePickerPresented = false
    @FocusState private var focusedField: FocusedField?
    private enum FocusedField { case name, amount, rangeEnd }
    let currency: BudgetCurrency

    var body: some View {
        ReviewSheetContent {
            ReviewSheetHeader(
                title: session.scheduleID == nil ? "New Schedule" : "Edit Schedule",
                subtitle: "Changes are saved on this device and sync later."
            )
            if let notice = session.notice { noticeCard(notice) }
            if session.isPrivacyModeEnabled {
                Label("Names and amounts are hidden while Sample Values is on.", systemImage: "eye.slash")
                    .font(.footnote)
                    .foregroundStyle(ActualistTheme.warning)
            }
            metadataSection
            transactionSection
            dateSection
            postingSection
            if !session.capabilities.canEdit && session.scheduleID != nil {
                noticeCard("Actualist cannot edit this schedule yet.")
            }
        }
        .accessibilityIdentifier("schedule-editor")
        .scrollDismissesKeyboard(.interactively)
        // Controls inside win their own taps; a tap on empty space ends editing.
        .onTapGesture { focusedField = nil }
        .reviewSheetBottomBar {
            ReviewSheetSecondaryButton { coordinator.cancel() }
                .accessibilityIdentifier("schedule-editor-cancel")
            ReviewSheetPrimaryButton {
                coordinator.save(mutationRepository: mutationRepository)
            } label: {
                Text("Save")
            }
            .disabled(coordinator.isSubmitting)
            .accessibilityIdentifier("schedule-save-button")
        }
    }

    private var metadataSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionHeading("Schedule", symbol: "calendar")
            TextField(session.isPrivacyModeEnabled ? "Schedule name (hidden)" : "Schedule name (optional)", text: Binding(
                get: {
                    guard let draft else { return "" }
                    return session.isPrivacyModeEnabled && !draft.nameWasChanged ? "" : draft.name
                },
                set: { coordinator.setName($0) }
            ))
            .textInputAutocapitalization(.words)
            .focused($focusedField, equals: .name)
            .accessibilityIdentifier("schedule-editor-name")
            .reviewSheetFieldStyle()
            .disabled(session.scheduleID != nil && !session.capabilities.canEditMetadata)
            if session.scheduleID != nil && !session.capabilities.canEditMetadata {
                Text("Actualist cannot change the schedule name.").font(.footnote).foregroundStyle(ActualistTheme.secondaryText)
            }
        }
        .actualistReviewCard()
    }

    private var transactionSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionHeading("Transaction", symbol: "arrow.left.arrow.right")
            formRow("Account") {
                Picker("Account", selection: Binding(
                    get: { draft?.accountID },
                    set: { coordinator.setAccount($0) }
                )) {
                    if let accountID = draft?.accountID,
                       !session.choices.accounts.contains(where: { $0.id == accountID }) {
                        Text("Current account (unavailable)").tag(Optional(accountID))
                    }
                    Text("Choose account").tag(String?.none)
                    ForEach(session.choices.accounts) { account in
                        Text(account.title).tag(Optional(account.id))
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .accessibilityIdentifier("schedule-editor-account")
            }
            .disabled(!isCreate && !session.capabilities.canEditAccount)

            Button {
                isPayeePickerPresented = true
            } label: {
                HStack(spacing: 8) {
                    Text("Payee").foregroundStyle(ActualistTheme.primaryText)
                    Spacer(minLength: 12)
                    Text(session.choices.payeeTitle(for: draft?.payeeID))
                        .foregroundStyle(ActualistTheme.secondaryText)
                        .lineLimit(1)
                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(ActualistTheme.secondaryText)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!isCreate && !session.capabilities.canEditPayee)
            .accessibilityIdentifier("schedule-editor-payee")
            .sheet(isPresented: $isPayeePickerPresented) {
                PayeePickerView(
                    title: "Payee",
                    items: session.choices.payeePickerItems,
                    selectedIDs: Set(draft?.payeeID.map { [$0] } ?? []),
                    allowsMultipleSelection: false,
                    isLoading: false,
                    searchPrompt: "Search payees",
                    onSelect: { coordinator.setPayee($0) },
                    onClear: { coordinator.setPayee(nil) }
                )
            }

            formRow("Amount type") {
                Picker("Amount type", selection: Binding(
                    get: { draft?.amountMode ?? .exact },
                    set: { coordinator.setAmountMode($0) }
                )) {
                    ForEach(ScheduleEditorAmountMode.allCases) { mode in Text(mode.title).tag(mode) }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .accessibilityIdentifier("schedule-editor-amount-type")
            }
            .disabled(!isCreate && !session.capabilities.canEditAmount)
            let amountLayout = dynamicTypeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
                : AnyLayout(HStackLayout(spacing: 8))
            amountLayout {
                HStack(spacing: 8) {
                    ScheduleAmountSignToggle(sign: draft?.amountSign ?? .spend) {
                        coordinator.setAmountSign((draft?.amountSign ?? .spend).toggled)
                    }
                    .accessibilityIdentifier("schedule-editor-sign")
                    TextField("Amount", text: Binding(
                        get: {
                            guard let draft else { return "" }
                            return session.isPrivacyModeEnabled && !draft.amountInputWasEdited ? "" : draft.amountText
                        },
                        set: { coordinator.setAmount($0) }
                    ))
                    .keyboardType(.decimalPad)
                    .autocorrectionDisabled()
                    .focused($focusedField, equals: .amount)
                    .accessibilityIdentifier("schedule-editor-amount")
                    .reviewSheetFieldStyle()
                }
                if draft?.amountMode == .range {
                    Text("to").foregroundStyle(ActualistTheme.secondaryText)
                    TextField("Amount", text: Binding(
                        get: {
                            guard let draft else { return "" }
                            return session.isPrivacyModeEnabled && !draft.rangeEndInputWasEdited ? "" : draft.rangeEndText
                        },
                        set: { coordinator.setRangeEnd($0) }
                    ))
                    .keyboardType(.decimalPad)
                    .autocorrectionDisabled()
                    .focused($focusedField, equals: .rangeEnd)
                    .accessibilityIdentifier("schedule-editor-amount-upper")
                    .reviewSheetFieldStyle()
                }
            }
            .disabled(!isCreate && !session.capabilities.canEditAmount)
            if draft?.amountWasUnsupported == true && draft?.amountWasChanged == false {
                Text("The original amount stays as it is.")
                    .font(.footnote)
                    .foregroundStyle(ActualistTheme.secondaryText)
            }
            Text("Amounts use this budget’s currency.")
                .font(.footnote)
                .foregroundStyle(ActualistTheme.secondaryText)
        }
        .actualistReviewCard()
    }

    /// A descriptor on the left with its control on the right, like the
    /// Payee row.
    private func formRow<Control: View>(_ title: String, @ViewBuilder control: () -> Control) -> some View {
        HStack(spacing: 8) {
            Text(title).foregroundStyle(ActualistTheme.primaryText)
            Spacer(minLength: 12)
            control()
        }
    }

    private var dateSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionHeading("Date", symbol: "calendar.badge.clock")
            Picker("Schedule type", selection: Binding(
                get: { draft?.dateMode ?? .oneTime },
                set: { coordinator.setDateMode($0) }
            )) {
                ForEach(ScheduleEditorDateMode.allCases) { mode in Text(mode.title).tag(mode) }
            }
            .pickerStyle(.segmented)
            .disabled(!isCreate && !session.canEditDate)

            formRow("Date match") {
                Picker("Date match", selection: Binding(
                    get: { draft?.operation ?? "is" },
                    set: { coordinator.setOperation($0) }
                )) {
                    Text("On date").tag("is")
                    Text("About this date").tag("isapprox")
                }
                .pickerStyle(.menu)
                .labelsHidden()
            }
            .disabled(!isCreate && !session.canEditDate)

            if draft?.dateMode == .oneTime {
                DatePicker("Date", selection: oneTimeDate, displayedComponents: .date)
                    .datePickerStyle(.compact)
                    .accessibilityIdentifier("schedule-editor-one-time-date")
            } else if let draft {
                ScheduleRecurrenceControls(draft: Binding(
                    get: { self.draft ?? draft },
                    set: { updated in coordinator.updateDraft { $0 = updated } }
                ))
            }
            if session.scheduleID != nil && !session.canEditDate {
                Text(dateLimitationText)
                    .font(.footnote)
                    .foregroundStyle(ActualistTheme.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .actualistReviewCard()
        .disabled(!isCreate && !session.canEditDate)
    }

    private var postingSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionHeading("Options", symbol: "slider.horizontal.3")
            Toggle("Automatically post after sync", isOn: Binding(
                get: { draft?.postsTransaction ?? false },
                set: { coordinator.setPostsTransaction($0) }
            ))
            .disabled(!isCreate && !session.capabilities.canEditMetadata)
            if draft?.postsTransaction == true {
                ReviewSheetFootnote("Transactions post automatically the next time your budget syncs.")
            }
            formRow("Upcoming window") {
                Picker("Upcoming window", selection: Binding(
                    get: { draft?.upcomingLength ?? "__budget_default__" },
                    set: { coordinator.setUpcomingLength($0 == "__budget_default__" ? nil : $0) }
                )) {
                    Text("Budget default").tag("__budget_default__")
                    Text("7 days").tag("7")
                    Text("14 days").tag("14")
                    Text("30 days").tag("30")
                    Text("Current month").tag("currentMonth")
                    Text("One month").tag("oneMonth")
                }
                .pickerStyle(.menu)
                .labelsHidden()
            }
            .disabled(!isCreate && !session.capabilities.canEditMetadata)
        }
        .actualistReviewCard()
    }

    private var oneTimeDate: Binding<Date> {
        Binding(
            get: { ScheduleEditorDraft.date(from: draft?.oneTimeDayID ?? session.asOfDayID) },
            set: { coordinator.setOneTimeDay($0) }
        )
    }

    private var draft: ScheduleEditorDraft? {
        switch coordinator.state {
        case .editing(let current): current.draft
        default: nil
        }
    }

    private var isCreate: Bool { session.scheduleID == nil }

    private var dateLimitationText: String {
        if draft?.hasUnsupportedDatePatterns == true {
            return "Actualist cannot edit this schedule’s dates. They will stay as they are."
        }
        return "Actualist cannot edit these dates. They will stay as they are."
    }

    private func sectionHeading(_ title: String, symbol: String) -> some View {
        Label(title, systemImage: symbol)
            .font(.headline.weight(.bold))
            .foregroundStyle(ActualistTheme.primaryText)
    }

    private func noticeCard(_ message: String) -> some View {
        ReviewSheetNotice(
            message: message,
            symbol: "exclamationmark.triangle.fill",
            tone: .warning,
            font: .footnote,
            padding: 12
        )
    }
}
