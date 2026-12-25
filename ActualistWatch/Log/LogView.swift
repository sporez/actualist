import SwiftUI

struct LogView: View {
    @Environment(WatchClient.self) private var client
    @State private var model: LogModel?
    let categoryID: String?

    var body: some View {
        Group {
            // An entry in progress shows real names, so it goes when the phone turns on Sample
            // Values, erases its data or opens another budget.
            if let model, model.isAllowed(by: client.state) {
                LogFlowView(model: model)
            } else {
                LogUnavailableView(usesSampleValues: client.state?.budget?.usesSampleValues == true)
            }
        }
        .onChange(of: client.state, initial: true) {
            // An entry keeps the budget it started with. A screen without one starts as soon as
            // the phone sends a budget that takes entries.
            guard model?.isAllowed(by: client.state) != true else { return }
            model = LogModel(budget: client.state?.budget, categoryID: categoryID)
            #if DEBUG
            if let model { WatchPreviewLaunch.apply(to: model) }
            #endif
        }
    }
}

private struct LogUnavailableView: View {
    let usesSampleValues: Bool

    var body: some View {
        ContentUnavailableView(
            "Can't Log Yet", systemImage: "iphone",
            description: Text(usesSampleValues
                ? "Turn off Sample Values on your iPhone to log from your watch."
                : "Open your budget on your iPhone first.")
        )
    }
}

private struct LogFlowView: View {
    @Environment(\.watchPalette) private var palette
    @Bindable var model: LogModel

    var body: some View {
        if case .finished(let result) = model.phase {
            LogResultView(result: result, amountText: model.signedAmountText)
        } else {
            NavigationStack(path: $model.path) {
                AmountPadView(model: model)
                    .navigationDestination(for: LogModel.Step.self) { step in
                        Group {
                            switch step {
                            case .payee: PayeeStepView(model: model)
                            case .review: ReviewStepView(model: model)
                            case .category: CategoryStepView(model: model)
                            case .account: AccountStepView(model: model)
                            }
                        }
                        .containerBackground(for: .navigation) { WatchBackdrop() }
                    }
            }
            .tint(palette.accent)
            .foregroundStyle(palette.primaryText)
        }
    }
}

// MARK: - Amount

private struct AmountPadView: View {
    @Environment(\.watchPalette) private var palette
    let model: LogModel

    var body: some View {
        VStack(spacing: 5) {
            HStack(spacing: 6) {
                Button { model.toggleDirection() } label: {
                    Image(systemName: isExpense ? "minus" : "plus")
                        .font(.footnote.weight(.heavy))
                        .foregroundStyle(isExpense ? palette.primaryText : palette.positiveForeground)
                        .frame(width: 28, height: 28)
                        .background(isExpense ? palette.control : palette.positive, in: Circle())
                        .frame(width: 44, height: 36)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(isExpense ? "Expense" : "Income")
                .accessibilityHint("Switches between expense and income")
                Spacer(minLength: 0)
                Text(model.draft.amountText)
                    .font(.watchAmount(.title2))
                    .foregroundStyle(model.draft.hasAmount ? palette.primaryText : palette.secondaryText.opacity(0.6))
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                    .contentTransition(.numericText())
                    .privacySensitive()
                    .animation(.snappy(duration: 0.15), value: model.draft.amountText)
            }
            .padding(.trailing, 10)
            Grid(horizontalSpacing: 4, verticalSpacing: 4) {
                ForEach([[1, 2, 3], [4, 5, 6], [7, 8, 9]], id: \.self) { row in
                    GridRow { ForEach(row, id: \.self, content: digitKey) }
                }
                GridRow {
                    Button { model.draft.deleteLastDigit() } label: { Image(systemName: "delete.left.fill") }
                        .buttonStyle(PadKeyStyle(fill: .clear, foreground: palette.secondaryText, screenCorner: .leading))
                        .simultaneousGesture(LongPressGesture().onEnded { _ in model.draft.clearAmount() })
                        .accessibilityLabel("Delete")
                    digitKey(0)
                    Button { model.finishAmount() } label: { Image(systemName: "arrow.right").fontWeight(.heavy) }
                        .buttonStyle(PadKeyStyle(
                            fill: palette.positive, foreground: palette.positiveForeground, screenCorner: .trailing
                        ))
                        .disabled(!model.draft.hasAmount)
                        .handGestureShortcut(.primaryAction)
                        .accessibilityLabel("Next")
                }
            }
        }
        .padding(.horizontal, 2)
        .padding(.bottom, 12)
        .ignoresSafeArea(edges: .bottom)
        .sensoryFeedback(.selection, trigger: model.draft.minorUnits)
        .containerBackground(for: .navigation) { WatchBackdrop() }
    }

    private var isExpense: Bool { model.draft.direction == .expense }

    private func digitKey(_ digit: Int) -> some View {
        Button { model.draft.append(digit: digit) } label: { Text(digit, format: .number) }
            .buttonStyle(PadKeyStyle(fill: palette.control, foreground: palette.primaryText))
    }
}

/// Keys fill the grid, so the pad uses the whole screen on every watch size.
private struct PadKeyStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    let fill: Color
    let foreground: Color
    /// The side on which the key sits in a corner of the screen. The glass is round there and
    /// would cut the key, although a screenshot shows it whole.
    var screenCorner: Edge.Set = []

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(.title3, design: .rounded, weight: .semibold))
            .foregroundStyle(foreground)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(fill, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .padding(screenCorner, 12)
            .contentShape(Rectangle())
            .opacity(isEnabled ? 1 : 0.35)
            .scaleEffect(configuration.isPressed ? 0.93 : 1)
            .brightness(configuration.isPressed ? 0.12 : 0)
            .animation(.snappy(duration: 0.12), value: configuration.isPressed)
    }
}

// MARK: - Payee

private struct PayeeStepView: View {
    @Environment(\.watchPalette) private var palette
    @State private var typedName = ""
    let model: LogModel

    var body: some View {
        List {
            TextField("Say or type a name", text: $typedName)
                .onSubmit { if !typedName.isEmpty { model.name(payee: typedName) } }
            Group {
                ForEach(model.options.payees) { payee in
                    Button { model.choose(payee: payee) } label: {
                        Text(payee.name).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                Button("No Payee") { model.choose(payee: nil) }
            }
            .watchListRow(palette)
        }
        .navigationTitle(model.draft.direction == .expense ? "Paid To" : "Received From")
    }
}

// MARK: - Review

private struct ReviewStepView: View {
    @Environment(WatchClient.self) private var client
    @Environment(\.watchPalette) private var palette
    let model: LogModel

    var body: some View {
        ScrollView {
            VStack(spacing: 5) {
                Text(model.signedAmountText)
                    .privacySensitive()
                    .font(.watchAmount(.title2))
                    .foregroundStyle(model.draft.direction == .income ? palette.incomeTransactionAmount : palette.primaryText)
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                if model.phase == .failed {
                    Text("Your watch could not keep this entry. Try again.")
                        .font(.caption2)
                        .foregroundStyle(palette.danger)
                        .multilineTextAlignment(.center)
                }
                row("Payee", model.draft.payee?.name ?? "None", step: .payee)
                if !model.accountIsOffBudget {
                    row("Category", model.categoryName, step: .category)
                }
                row("Account", model.accountName, step: .account)
            }
            .padding(.horizontal, 4)
        }
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button {
                    Task { await model.save(with: client) }
                } label: {
                    Image(systemName: "checkmark")
                        .foregroundStyle(palette.positiveForeground)
                        .symbolEffect(.pulse, isActive: model.phase == .saving)
                }
                .tint(palette.positive)
                .disabled(model.phase == .saving)
                .handGestureShortcut(.primaryAction)
                .accessibilityLabel("Save")
            }
        }
    }

    private func row(_ title: String, _ value: String, step: LogModel.Step) -> some View {
        NavigationLink(value: step) {
            WatchCard(verticalPadding: 5) {
                HStack(spacing: 4) {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(title).font(.caption2).foregroundStyle(palette.secondaryText)
                        Text(value).font(.body.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.8)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(palette.secondaryText)
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
    }
}

private struct CategoryStepView: View {
    @Environment(\.watchPalette) private var palette
    let model: LogModel

    var body: some View {
        List {
            Group {
                choice("Automatic", detail: nil, id: nil)
                ForEach(model.categories) { group in
                    Section(group.name) {
                        ForEach(group.categories) { choice($0.name, detail: $0.available, id: $0.id) }
                    }
                }
                if model.draft.direction == .income {
                    ForEach(model.options.incomeCategories) { choice($0.name, detail: nil, id: $0.id) }
                }
            }
            .watchListRow(palette)
        }
        .navigationTitle("Category")
    }

    private func choice(_ name: String, detail: WatchAmount?, id: String?) -> some View {
        Button { model.choose(category: id) } label: {
            HStack {
                VStack(alignment: .leading, spacing: 0) {
                    Text(name).lineLimit(1)
                    if let detail {
                        Text(detail.text)
                            .privacySensitive()
                            .font(.caption2)
                            .foregroundStyle(detail.tone == .negative ? palette.danger : palette.secondaryText)
                    }
                }
                Spacer(minLength: 0)
                if model.draft.categoryID == id {
                    Image(systemName: "checkmark").foregroundStyle(palette.positive).fontWeight(.bold)
                }
            }
        }
        .accessibilityAddTraits(model.draft.categoryID == id ? .isSelected : [])
    }
}

private struct AccountStepView: View {
    @Environment(\.watchPalette) private var palette
    let model: LogModel

    var body: some View {
        List(model.budget.accounts) { account in
            Button { model.choose(account: account.id) } label: {
                HStack {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(account.name).lineLimit(1)
                        if let balance = account.balance {
                            Text(balance.text).font(.caption2).foregroundStyle(palette.secondaryText).privacySensitive()
                        }
                    }
                    Spacer(minLength: 0)
                    if model.draft.accountID == account.id {
                        Image(systemName: "checkmark").foregroundStyle(palette.positive).fontWeight(.bold)
                    }
                }
            }
            .accessibilityAddTraits(model.draft.accountID == account.id ? .isSelected : [])
            .watchListRow(palette)
        }
        .navigationTitle("Account")
    }
}
