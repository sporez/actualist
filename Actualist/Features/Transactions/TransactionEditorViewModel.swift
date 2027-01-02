import Foundation
import SwiftUI
import Observation

enum TransactionFlowKind: String, CaseIterable, Identifiable {
    case spend = "Spend"
    case inflow = "Inflow"

    var id: String { rawValue }
}

@MainActor
@Observable
final class TransactionEditorViewModel {
    private let originalImportedPayee: String?
    private let originalIsParent: Bool
    private let originalIsChild: Bool
    private var categoryState = TransactionEditorCategoryState()
    var splitState = TransactionSplitEditorState()
    private let rulePreviewCoordinator = TransactionRulePreviewCoordinator()
    let mutationCoordinator: TransactionEditorMutationCoordinator
    let deleteReview = TransactionRuleDeleteReview()

    var kind: TransactionFlowKind = .spend
    var amountDigits = ""
    var payeeName = ""
    var selectedPayeeID: String?
    var selectedAccountID: String?
    var date = Date()
    var notes = ""
    var isCleared = false
    var accounts: [ActualAccount] = []
    var openAccounts: [ActualAccount] { accounts.filter { !$0.closed } }
    var categories: [ActualCategory] = []
    var categoryGroups: [TransactionEditorCategoryGroup] = []
    var payees: [ActualPayee] = []
    var isLoading = false
    var isLoadingCategoryBalances = false
    var currency: BudgetCurrency = .usd
    var errorMessage: String?
    var draftBaseline: TransactionEditorDraftSnapshot?
    var submissionState: TransactionSubmissionState {
        mutationCoordinator.submissionState
    }
    private var loadedCategoryBalanceMonth: String?

    init(
        editing transaction: ActualTransaction? = nil,
        payeeName fallbackPayeeName: String? = nil,
        categoryName fallbackCategoryName: String? = nil,
        categoryKind: TransactionCategoryKind? = nil
    ) {
        originalImportedPayee = transaction?.importedPayee
        originalIsParent = transaction?.isParent ?? false
        originalIsChild = transaction?.isChild ?? false
        mutationCoordinator = TransactionEditorMutationCoordinator(transaction: transaction)
        categoryState = TransactionEditorCategoryState(
            categoryID: transaction?.isParent == true ? nil : transaction?.category,
            fallbackName: transaction?.isParent == true ? nil : fallbackCategoryName,
            builtInLabel: transaction?.isParent == true ? nil : categoryKind?.builtInLabel
        )

        if let transaction {
            apply(transaction, payeeName: fallbackPayeeName)
        }
    }

    var isEditing: Bool {
        mutationCoordinator.isEditing
    }

    var title: String {
        isEditing ? "Edit Transaction" : "Add Transaction"
    }

    var canSave: Bool {
        amountCents > 0
            && selectedAccountID != nil
            && splitState.validate(parentSignedAmount: signedAmountCents) != .mismatch
            && (!isEditing || (
                mutationCoordinator.transactionID != nil
                    && mutationCoordinator.originalMonth != nil
            ))
            && !isSubmitting
            && !isPreviewingRules
            && !deleteReview.blocksSave
            && mutationCoordinator.presentation == nil
    }

    var signedAmountCents: Int {
        kind == .spend ? -amountCents : amountCents
    }

    var isSubmitting: Bool {
        mutationCoordinator.isSubmitting
    }

    /// False while a save or reconciled-write step is in flight, so the sheet
    /// cannot be closed before its outcome (including a failure) is visible.
    var isDismissible: Bool {
        !mutationCoordinator.isBusy
    }

    var isPreviewingRules: Bool {
        rulePreviewCoordinator.isRunning
    }

    var skippedRuleNotice: String? {
        rulePreviewCoordinator.skippedUnsupportedRule ? SkippedRuleNotice.message : nil
    }

    var selectedCategoryID: String? {
        isSplit ? nil : categoryState.selectedCategoryID
    }

    var splitRows: [TransactionSplitEditorRow] {
        splitState.splitRows
    }

    var saveButtonTitle: String {
        switch submissionState {
        case .draft, .failed:
            isEditing ? "Update" : "Save"
        case .submitting:
            isEditing ? "Updating" : "Saving"
        case .refetching:
            "Refreshing"
        case .clean, .cleanWithSkippedRule:
            isEditing ? "Updated" : "Saved"
        }
    }

    var amountCents: Int {
        Int(amountDigits) ?? 0
    }

    var formattedAmount: String {
        currency.showingStoredFraction(of: amountCents).formatted(amountCents)
    }

    var amountColor: Color {
        kind == .spend ? ActualistTheme.danger : ActualistTheme.positive
    }

    var isSplit: Bool {
        splitState.isSplit
    }

    var isCategoryReadOnly: Bool {
        if let crossesBudget = selectedTransferCrossesBudget {
            return !crossesBudget
        }
        return selectedAccountIsOffBudget || categoryState.builtInLabel == .offBudget
    }

    private var selectedAccountIsOffBudget: Bool {
        payeeOptions.isOffBudget(accountID: selectedAccountID)
    }

    private var selectedTransferCrossesBudget: Bool? {
        payeeOptions.transferCrossesBudget(payeeID: selectedPayeeID, from: selectedAccountID)
    }

    func isTransferWithinBudget(_ payeeID: String?) -> Bool {
        payeeOptions.transferCrossesBudget(payeeID: payeeID, from: selectedAccountID) == false
    }

    var splitRemainingCents: Int {
        splitState.remainingCents(parentSignedAmount: signedAmountCents)
    }

    var splitRemainingStatusText: String {
        splitState.remainingStatusText(parentSignedAmount: signedAmountCents, currency: currency)
    }

    var selectedCategoryName: String {
        if (selectedAccountIsOffBudget || categoryState.builtInLabel == .offBudget)
            && selectedTransferCrossesBudget != true {
            return BuiltInCategoryLabel.offBudget.text
        }

        if isSplit {
            return "Split"
        }

        guard let selectedCategoryID else {
            if selectedPayeeIsTransfer {
                // Cross-budget transfers need a category on the budget side.
                return isCategoryReadOnly ? BuiltInCategoryLabel.accountTransfer.text : "Select Category"
            }
            if categoryState.builtInLabel == .accountTransfer {
                return BuiltInCategoryLabel.accountTransfer.text
            }
            if let fallback = categoryState.selectedCategoryFallbackName?.trimmingCharacters(in: .whitespacesAndNewlines),
               !fallback.isEmpty {
                return fallback.actualistCategoryNameParts.name
            }
            return isEditing ? BuiltInCategoryLabel.uncategorized.text : "Select Category"
        }

        guard let category = categories.first(where: { $0.id == selectedCategoryID }) else {
            return categoryState.selectedCategoryFallbackName?.actualistCategoryNameParts.name ?? "Select Category"
        }

        return category.name.actualistCategoryNameParts.name
    }

    var selectedAccountName: String {
        guard let selectedAccountID,
              let account = accounts.first(where: { $0.id == selectedAccountID }) else {
            return "Select Account"
        }

        return account.name
    }

    var selectedPayeeName: String {
        let trimmed = payeeName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return "Select Payee"
        }

        if let selectedPayeeID,
           payees.first(where: { $0.id == selectedPayeeID })?.transferAccount != nil {
            return "Transfer: \(trimmed)"
        }

        return trimmed
    }

    /// The bank's own text for the payee. Choosing another payee leaves it as it is.
    var importedPayeeText: String? {
        originalImportedPayee.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
    }

    private var selectedPayeeIsTransfer: Bool {
        guard let selectedPayeeID else {
            return false
        }
        return payees.first(where: { $0.id == selectedPayeeID })?.transferAccount != nil
    }

    var payeeOptions: TransactionEditorPayeeOptions {
        TransactionEditorPayeeOptions(accounts: accounts, payees: payees)
    }

    /// What the amount's number pad holds: typed digits, while `amountDigits` is stored minor units.
    var amountFieldDigits: String {
        amountDigits.isEmpty ? "" : BudgetMoneyInputFormat.digitFieldText(minorUnits: amountCents, currency: currency)
    }

    func setAmountInput(_ value: String) {
        let digits = TransactionSplitEditorState.sanitizedAmountDigits(value)
        // An unchanged field keeps the exact stored amount, including a fraction of a whole yen.
        guard digits != amountFieldDigits,
              let amount = BudgetMoneyInputFormat.digitFieldMinorUnits(digits, currency: currency) else { return }
        amountDigits = digits.isEmpty ? "" : String(amount)
    }

    func categorySelectionGroups(matching searchText: String) -> [TransactionEditorCategoryGroup] {
        let groups = categoryGroups.isEmpty
            ? TransactionEditorCategoryOptions.fallbackGroups(categories: categories) : categoryGroups
        return TransactionEditorCategoryOptions.matching(groups, query: searchText)
    }

    var payeePickerItems: [PayeePickerItem] {
        TransactionEditorPayeeOptions(accounts: openAccounts, payees: payees).pickerItems
    }

    func selectPayee(id: String, using appState: AppState) async {
        guard let payee = payees.first(where: { $0.id == id }) else { return }
        selectPayee(payee)
        await previewRules(using: appState)
    }

    func useCustomPayee(_ name: String, using appState: AppState) async {
        useCustomPayee(name)
        await previewRules(using: appState)
    }

    private func previewRules(using appState: AppState) async {
        guard let budgetID = appState.settings.selectedBudgetID else { return }
        await previewRules(budgetID: budgetID, repository: appState.transactionRepository,
                           currentBudgetID: { appState.settings.selectedBudgetID })
    }

    func selectPayee(_ payee: ActualPayee, updatesSplits: Bool = true) {
        let name = payeeOptions.displayName(for: payee)
        if updatesSplits {
            splitState.inheritParentPayee(payee, replacing: selectedPayeeID, name: name,
                                          clearsCategory: isTransferWithinBudget(payee.id))
        }
        selectedPayeeID = payee.id
        payeeName = name
        if !isSplit, payee.transferAccount != nil, isCategoryReadOnly { categoryState.clear() }
    }

    func applyShortcutPrefill(_ prefill: ShortcutEditorPrefill) {
        kind = prefill.direction
        if let amount = prefill.amountMinorUnits {
            amountDigits = String(abs(amount))
        }
        if let notes = prefill.notes {
            self.notes = notes
        }
        if let accountID = prefill.accountID {
            selectedAccountID = accountID
        }
        if let payeeID = prefill.payeeID {
            selectedPayeeID = payeeID
        }
        if let payeeName = prefill.payeeName?.trimmingCharacters(in: .whitespacesAndNewlines),
           !payeeName.isEmpty {
            self.payeeName = payeeName
        }
        if let categoryID = prefill.categoryID {
            categoryState.selectCategory(id: categoryID, name: prefill.categoryName)
        } else if let categoryName = prefill.categoryName?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !categoryName.isEmpty {
            categoryState = TransactionEditorCategoryState(categoryID: nil, fallbackName: categoryName)
        }
    }

    func selectAccount(_ account: ActualAccount) {
        selectedAccountID = account.id
        normalizeCategoryForSelectedAccount()
    }

    func useCustomPayee(_ name: String) {
        selectedPayeeID = nil
        payeeName = name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func clearCategory() {
        categoryState.clear()
    }

    func selectCategory(_ category: ActualCategory) {
        guard !isCategoryReadOnly else {
            return
        }

        guard let categoryID = category.id else {
            return
        }

        categoryState.selectCategory(id: categoryID, name: category.name)
    }

    func selectCategory(_ option: TransactionEditorCategoryOption) {
        guard !isCategoryReadOnly else {
            return
        }

        categoryState.selectCategory(id: option.id, name: option.title)
    }

    /// As on Actual's mobile page, any unsplit transaction splits, a transfer or off-budget one too.
    /// A split line opened on its own keeps to its category's rule.
    var offersSplit: Bool {
        !isSplit && !(originalIsChild && isCategoryReadOnly)
    }

    func beginSplit() {
        guard offersSplit else {
            return
        }

        // A category the transaction cannot show, or one for a transfer's other side, goes to no line.
        if isCategoryReadOnly || selectedAccountIsOffBudget { categoryState.clear() }
        splitState.convertToSplit(
            parentPayeeID: selectedPayeeID,
            parentPayeeName: payeeName.trimmingCharacters(in: .whitespacesAndNewlines),
            parentPayeeIsTransfer: selectedPayeeIsTransfer,
            parentCategoryID: selectedCategoryID,
            parentCategoryName: selectedCategoryID == nil ? nil : selectedCategoryName
        )
        // As in Actual, the payee goes and the category stays under the split until every line is removed.
        selectedPayeeID = nil
        payeeName = ""
    }

    func addSplit() {
        splitState.addChild(
            parentPayeeID: selectedPayeeID,
            parentPayeeName: payeeName.trimmingCharacters(in: .whitespacesAndNewlines),
            parentPayeeIsTransfer: selectedPayeeIsTransfer,
            categoryID: categoryState.selectedCategoryID,
            categoryName: categoryState.selectedCategoryID == nil ? nil : categoryState.selectedCategoryFallbackName,
            clearsCategory: { isTransferWithinBudget($0) }
        )
    }

    func setSplitAmount(rowID: String, value: String) {
        splitState.setAmountDigits(id: rowID, value: value, defaultNegative: kind == .spend, currency: currency)
    }

    func removeSplit(rowID: String) {
        splitState.removeChild(id: rowID)
        // The category kept under the split does not apply to a transfer within the budget.
        if !isSplit, isTransferWithinBudget(selectedPayeeID) { categoryState.clear() }
    }

    func autoDistributeSplitMismatch() {
        do {
            try splitState.autoDistribute(parentSignedAmount: signedAmountCents)
        } catch {
            errorMessage = "The split amounts add up to more than this transaction can hold."
        }
    }

    func load(using appState: AppState, prefilledAccount: ActualAccount?) async {
        guard let budgetID = appState.settings.selectedBudgetID else { return }
        let store = appState.localFirstStore
        currency = store.budgetCurrency(budgetID: budgetID)
        if !isEditing, selectedAccountID == nil, let prefilledAccount { selectedAccountID = prefilledAccount.id }
        isLoading = true
        errorMessage = nil

        do {
            let month = YearMonth(date: date).rawValue
            let options = try await appState.transactionRepository.editorOptions(budgetID: budgetID, month: month)
            let preferredIDs = appState.settings.accountOrderByBudgetID[budgetID] ?? []
            var initial: ActualAccount?
            if !isEditing, selectedAccountID == nil {
                let displays = options.accounts.map { AccountDisplay(account: $0, balance: nil) }
                initial = AccountListLayout.openDefault(in: displays, id: appState.defaultAccountID(forBudgetID: budgetID))
                if initial == nil {
                    // The editor shows the fallback account for review before saving.
                    let groups: [ActualAccountGroup]
                    do { groups = try await store.accounts.loadedAccountGroups(budgetID: budgetID) }
                    catch where !error.isCancellation && !Task.isCancelled { groups = [] }
                    initial = AccountListLayout.firstOpenAccount(displays: displays, groups: groups, preferredIDs: preferredIDs)
                }
            }
            // An opening budget may have published the number pad's currency scale meanwhile.
            currency = store.budgetCurrency(budgetID: budgetID)
            apply(options, loadedMonth: month, preferredAccountIDs: preferredIDs)
            if selectedAccountID == nil, let initial { selectedAccountID = initial.id }
        } catch {
            errorMessage = error.userFacingMessage
        }

        isLoading = false
        captureDraftBaselineIfNeeded()
    }

    func refreshCategoryBalancesIfNeeded(using appState: AppState) async {
        guard let budgetID = appState.settings.selectedBudgetID else {
            return
        }
        let repository = appState.transactionRepository
        let preferredAccountIDs = appState.settings.accountOrderByBudgetID[budgetID] ?? []

        await refreshCategoryBalancesIfNeeded(
            budgetID: budgetID,
            repository: repository,
            preferredAccountIDs: preferredAccountIDs
        )
    }

    func refreshCategoryBalancesIfNeeded(
        budgetID: String,
        repository: any TransactionRepositoryProtocol,
        preferredAccountIDs: [String] = []
    ) async {
        let month = YearMonth(date: date).rawValue
        guard loadedCategoryBalanceMonth != month else {
            return
        }

        isLoadingCategoryBalances = true
        defer { isLoadingCategoryBalances = false }

        do {
            let options = try await repository.editorOptions(budgetID: budgetID, month: month)
            guard !Task.isCancelled, YearMonth(date: date).rawValue == month else { return }
            apply(options, loadedMonth: month, preferredAccountIDs: preferredAccountIDs)
            errorMessage = nil
        } catch {
            guard !Task.isCancelled, YearMonth(date: date).rawValue == month else { return }
            errorMessage = error.userFacingMessage
        }
    }

    func confirmRuleDelete(using appState: AppState) async -> Bool {
        guard let budgetID = appState.settings.selectedBudgetID else { return false }
        switch await mutationCoordinator.confirmRuleDelete(
            date: date,
            budgetID: budgetID,
            repository: appState.transactionRepository,
            deleteReview: deleteReview,
            didDelete: {}
        ) {
        case .saved:
            errorMessage = nil
            return true
        case .failed(let message):
            errorMessage = message
            return false
        case .unlocked, .awaitingReview, .cancelled:
            return false
        }
    }

    func requestClearedChange(_ value: Bool, using appState: AppState) async {
        guard let budgetID = appState.settings.selectedBudgetID else { return }
        do {
            isCleared = try await mutationCoordinator.requestClearedChange(
                value,
                budgetID: budgetID,
                reconciliationRepository: appState.reconciliationRepository
            )
            errorMessage = nil
        } catch {
            errorMessage = error.userFacingMessage
        }
    }

    func confirmReconciledMutation(using appState: AppState) async -> TransactionEditorMutationCoordinator.Outcome {
        guard let budgetID = appState.settings.selectedBudgetID else { return .cancelled }
        let outcome = await mutationCoordinator.confirmPending(
            validation: splitState.validate(parentSignedAmount: signedAmountCents),
            draft: TransactionDraftBuilder.makeSubmissionDraft(from: makeSubmissionInput()),
            date: date,
            budgetID: budgetID,
            repository: appState.transactionRepository,
            reconciliationRepository: appState.reconciliationRepository,
            deleteReview: deleteReview,
            didMutate: {}
        )
        switch outcome {
        case .saved, .unlocked:
            isCleared = outcome == .unlocked ? true : isCleared
            errorMessage = nil
        case .failed(let message):
            errorMessage = message
        case .awaitingReview, .cancelled:
            break
        }
        return outcome
    }

    func previewRules(
        budgetID: String,
        repository: any TransactionRepositoryProtocol,
        currentBudgetID: (@MainActor @Sendable () -> String?)? = nil
    ) async {
        guard !isSplit, !isCategoryReadOnly else {
            rulePreviewCoordinator.cancel()
            return
        }

        guard !selectedPayeeIsTransfer else {
            rulePreviewCoordinator.cancel()
            return
        }

        guard let request = makeRulePreviewRequest(budgetID: budgetID) else {
            rulePreviewCoordinator.cancel()
            return
        }

        let outcome = await rulePreviewCoordinator.preview(
            request: request,
            repository: repository,
            currentRequest: { [weak self] in
                let liveBudgetID = currentBudgetID?() ?? budgetID
                guard liveBudgetID == budgetID else {
                    return nil
                }
                return self?.makeRulePreviewRequest(budgetID: budgetID)
            }
        )
        switch outcome {
        case .applied(let preview):
            deleteReview.consider(preview)
            if !preview.deletesTransaction {
                applyRulePreview(preview)
            }
            errorMessage = nil
        case .unsupported:
            errorMessage = nil
        case .failed(let message):
            errorMessage = message
        case .stale:
            break
        }
    }

    func submit(
        budgetID: String,
        repository: any TransactionRepositoryProtocol
    ) async -> Bool {
        let validation = splitState.validate(
            parentSignedAmount: signedAmountCents
        )
        switch await mutationCoordinator.submit(
            validation: validation,
            draft: TransactionDraftBuilder.makeSubmissionDraft(from: makeSubmissionInput()),
            budgetID: budgetID,
            repository: repository
        ) {
        case .saved:
            errorMessage = nil
            return true
        case .failed(let message):
            errorMessage = message
            return false
        case .unlocked, .awaitingReview, .cancelled:
            return false
        }
    }

    private func makeRulePreviewRequest(budgetID: String) -> TransactionRulePreviewRequest? {
        TransactionDraftBuilder.makeRulePreviewRequest(from: makeRulePreviewInput(budgetID: budgetID))
    }

    private func makeSubmissionInput() -> TransactionDraftBuilder.SubmissionInput {
        TransactionDraftBuilder.SubmissionInput(
            accountID: selectedAccountID,
            amountCents: amountCents,
            kind: kind,
            payeeID: selectedPayeeID,
            payeeName: payeeName,
            notes: notes,
            cleared: isCleared,
            categoryID: selectedCategoryID,
            isCategoryReadOnly: isCategoryReadOnly,
            isSplit: isSplit,
            isTransfer: selectedPayeeIsTransfer,
            realImportedPayee: originalImportedPayee,
            reconciled: mutationCoordinator.isTransactionReconciled,
            originalIsParent: originalIsParent,
            date: date,
            splitDrafts: splitState.splitDrafts()
        )
    }

    private func makeRulePreviewInput(budgetID: String) -> TransactionDraftBuilder.RulePreviewInput {
        TransactionDraftBuilder.RulePreviewInput(
            accountID: selectedAccountID,
            amountCents: amountCents,
            kind: kind,
            payeeID: selectedPayeeID,
            payeeName: payeeName,
            notes: notes,
            cleared: isCleared,
            categoryID: selectedCategoryID,
            isCategoryReadOnly: isCategoryReadOnly,
            isTransfer: selectedPayeeIsTransfer,
            realImportedPayee: originalImportedPayee,
            reconciled: mutationCoordinator.isTransactionReconciled,
            originalIsParent: originalIsParent,
            date: date,
            budgetID: budgetID,
            categorySelection: categoryState
        )
    }

    private func applyRulePreview(_ preview: TransactionRulePreview) {
        guard !isSplit, !isCategoryReadOnly else {
            return
        }

        if !preview.splits.isEmpty {
            splitState.applyRuleSplits(preview.splits)
            categoryState.clear()
        } else if let categoryID = preview.categoryID {
            let categoryName = categories.first(where: { $0.id == categoryID })?.name
            categoryState.selectCategory(id: categoryID, name: categoryName)
        } else {
            categoryState.clear()
        }
        notes = preview.notes ?? ""
        if let accountID = preview.accountID, openAccounts.contains(where: { $0.id == accountID }) {
            selectedAccountID = accountID
        }
        if let payeeID = preview.payeeID,
           let payee = payees.first(where: { $0.id == payeeID }) {
            selectPayee(payee, updatesSplits: false)
        } else if preview.clearsPayee {
            useCustomPayee("")
        }
        if let amount = preview.amountMinorUnits {
            kind = amount < 0 ? .spend : .inflow
            amountDigits = String(amount.magnitude)
        }
        if let date = preview.date { self.date = date }
        if let cleared = preview.cleared { isCleared = cleared }
    }

    private func apply(_ transaction: ActualTransaction, payeeName fallbackPayeeName: String?) {
        let amount = transaction.amount ?? 0
        kind = amount >= 0 ? .inflow : .spend
        amountDigits = String(amount.magnitude)
        selectedAccountID = transaction.account
        selectedPayeeID = transaction.payee
        date = transaction.date.actualDate ?? date
        notes = transaction.notes ?? ""
        isCleared = transaction.cleared ?? false
        splitState.load(from: transaction)
        if transaction.isParent {
            categoryState.clear()
            payeeName = transaction.payeeName ?? ""
            return
        }

        // Like Actual, the editor keeps a row with no assigned payee payee-less.
        let hasPayee = !(transaction.payee ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if hasPayee,
           let fallbackPayeeName,
           !fallbackPayeeName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           fallbackPayeeName != TransactionRowSemantics.noPayeeText {
            payeeName = fallbackPayeeName
        } else if let transactionPayeeName = transaction.payeeName,
                  !transactionPayeeName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            payeeName = transactionPayeeName
        }
    }

    private func applyLoadedOptionNamesIfNeeded() {
        if let selectedPayeeID,
           let matchedPayee = payees.first(where: { $0.id == selectedPayeeID }) {
            // Keep the loaded row's name when the payee's destination is unavailable.
            let name = payeeOptions.displayName(for: matchedPayee)
            if !name.isEmpty { payeeName = name }
        }

        let categoryNames = categories.reduce(into: [String: String]()) { result, category in
            guard let id = category.id else { return }
            result[id] = category.name.actualistCategoryNameParts.name
        }
        categoryState.resolveNames(categoryNames)
        let payeeNames = payees.reduce(into: [String: String]()) { result, payee in
            guard let id = payee.id else { return }
            let name = payeeOptions.displayName(for: payee)
            if !name.isEmpty { result[id] = name }
        }
        let transferPayeeIDs = Set(payees.compactMap { payee -> String? in
            guard payee.transferAccount != nil else { return nil }
            return payee.id
        })
        splitState.resolveNames(
            categoryNames: categoryNames,
            payeeNames: payeeNames,
            transferPayeeIDs: transferPayeeIDs
        )
        resolvePrefillCategoryIfNeeded()
    }

    /// Only a new transaction can carry a category by name. A stored row without a category ID has
    /// none: its text is a display label, which a user's category can share.
    private func resolvePrefillCategoryIfNeeded() {
        guard !isEditing,
              categoryState.selectedCategoryID == nil,
              let fallback = categoryState.selectedCategoryFallbackName?.trimmingCharacters(in: .whitespacesAndNewlines),
              !fallback.isEmpty else {
            return
        }
        let match = categories.first { category in
            category.name.localizedCaseInsensitiveCompare(fallback) == .orderedSame
                || category.name.actualistCategoryNameParts.name.localizedCaseInsensitiveCompare(fallback) == .orderedSame
        }
        guard let match, let id = match.id else {
            return
        }
        categoryState.selectCategory(id: id, name: match.name)
    }

    func apply(_ options: TransactionEditorOptions, loadedMonth: String, preferredAccountIDs: [String] = []) {
        accounts = AccountOrderPreference.ordered(
            options.accounts,
            preferredIDs: preferredAccountIDs
        )
        categories = options.categories
        categoryGroups = options.categoryGroups
        payees = options.payees
        loadedCategoryBalanceMonth = loadedMonth
        applyLoadedOptionNamesIfNeeded()
        normalizeCategoryForSelectedAccount()
    }

    private func normalizeCategoryForSelectedAccount() {
        if selectedAccountIsOffBudget && (isSplit || selectedTransferCrossesBudget != true) {
            clearCategory()
            // Actual keeps a split's lines in an off-budget account and clears only their categories.
            splitState.clearCategories()
        }
    }
}
