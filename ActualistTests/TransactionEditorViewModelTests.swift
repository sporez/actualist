import Foundation
import Testing
@testable import Actualist

@MainActor
struct TransactionEditorViewModelTests {
    @Test func buildsSpendDraftForCustomPayee() async throws {
        let model = configuredModel()
        let repository = RecordingTransactionRepository()

        let saved = await model.submit(budgetID: "budget", repository: repository)

        #expect(saved)
        #expect(model.submissionState == .clean)

        let draft = try await repository.onlyDraft()
        #expect(draft.accountID == "checking")
        #expect(draft.amountMinorUnits == -1234)
        #expect(draft.payeeID == nil)
        #expect(draft.payeeName == "Corner Store")
        #expect(draft.categoryID == nil)
        #expect(draft.notes == "weekly groceries")
        #expect(draft.cleared == true)
    }

    @Test func buildsInflowDraftForSelectedPayeeAndCategory() async throws {
        let model = configuredModel()
        model.kind = .inflow
        model.selectedPayeeID = "employer"
        model.payeeName = "Employer"
        model.selectCategory(TransactionEditorCategoryOption(id: "income", title: "Income", amount: nil, valueText: nil))
        model.notes = "   "
        let repository = RecordingTransactionRepository()

        let saved = await model.submit(budgetID: "budget", repository: repository)

        #expect(saved)

        let draft = try await repository.onlyDraft()
        #expect(draft.amountMinorUnits == 1234)
        #expect(draft.payeeID == "employer")
        #expect(draft.payeeName == "Employer")
        #expect(draft.categoryID == "income")
        // A blank notes field is an empty string, as Actual's mobile editor sends it.
        #expect(draft.notes == "")
    }

    @Test func applyShortcutPrefillSetsPayeeCategoryAndAmount() {
        let model = TransactionEditorViewModel()
        model.applyShortcutPrefill(
            ShortcutEditorPrefill(
                accountID: "checking",
                amountMinorUnits: 1_250,
                payeeID: "coffee",
                payeeName: "Coffee Shop",
                categoryID: "groceries",
                categoryName: "Groceries",
                notes: "Latte",
                direction: .spend
            )
        )

        #expect(model.kind == .spend)
        #expect(model.amountDigits == "1250")
        #expect(model.selectedAccountID == "checking")
        #expect(model.selectedPayeeID == "coffee")
        #expect(model.payeeName == "Coffee Shop")
        #expect(model.selectedCategoryID == "groceries")
        #expect(model.selectedCategoryName == "Groceries")
        #expect(model.notes == "Latte")
    }

    @Test func applyShortcutPrefillResolvesCategoryNameWhenOptionsLoad() {
        let model = TransactionEditorViewModel()
        model.applyShortcutPrefill(ShortcutEditorPrefill(categoryName: "Dining"))
        #expect(model.selectedCategoryID == nil)
        #expect(model.selectedCategoryName == "Dining")

        model.apply(
            TransactionEditorOptions(
                accounts: [],
                categories: [
                    ActualCategory(id: "dining", name: "Dining", isIncome: false, hidden: false, groupID: "group")
                ],
                categoryGroups: [],
                payees: []
            ),
            loadedMonth: "2026-07"
        )
        #expect(model.selectedCategoryID == "dining")
    }

    @Test func prefilledEditModelMatchesTransaction() {
        let model = TransactionEditorViewModel(
            editing: ActualTransaction(
                id: "txn-1",
                account: "savings",
                date: "2026-06-13",
                amount: 4512,
                payee: "employer",
                payeeName: nil,
                importedPayee: "Imported Employer",
                category: "income",
                notes: "paycheck",
                cleared: .bool(true)
            ),
            payeeName: "Employer",
            categoryName: "Income"
        )

        #expect(model.isEditing)
        #expect(model.title == "Edit Transaction")
        #expect(model.kind == .inflow)
        #expect(model.amountDigits == "4512")
        #expect(model.payeeName == "Employer")
        #expect(model.selectedPayeeID == "employer")
        #expect(model.selectedAccountID == "savings")
        #expect(model.selectedCategoryID == "income")
        #expect(model.selectedCategoryName == "Income")
        #expect(model.notes == "paycheck")
        #expect(model.isCleared)
        #expect(model.saveButtonTitle == "Update")
    }

    @Test func transactionAmountsAreBoundedAndMinimumServerValuesDoNotTrap() {
        let model = TransactionEditorViewModel(
            editing: ActualTransaction(
                id: "txn-min",
                account: "checking",
                date: "2026-07-01",
                amount: Int.min,
                payee: nil,
                payeeName: "Payee",
                importedPayee: nil,
                category: nil,
                notes: nil,
                cleared: .bool(false)
            )
        )

        #expect(model.amountDigits == "9223372036854775808")
        #expect(model.amountCents == 0)

        model.setAmountInput(String(repeating: "9", count: 100))
        #expect(model.amountDigits.count == 16)
        #expect(model.amountCents == 9_999_999_999_999_999)
    }

    @Test func editingSubmitUpdatesExistingTransaction() async throws {
        let model = TransactionEditorViewModel(
            editing: ActualTransaction(
                id: "txn-1",
                account: "checking",
                date: "2026-05-31",
                amount: -1200,
                payee: nil,
                payeeName: "Corner Store",
                importedPayee: nil,
                category: nil,
                notes: nil,
                cleared: .bool(false)
            )
        )
        model.amountDigits = "1299"
        model.date = Self.date("2026-06-14")
        model.notes = "updated"
        let repository = RecordingTransactionRepository()

        let saved = await model.submit(budgetID: "budget", repository: repository)

        #expect(saved)
        #expect(model.submissionState == .clean)
        #expect(await repository.draftCount() == 0)

        let update = try await repository.onlyUpdate()
        #expect(update.transactionID == "txn-1")
        #expect(update.originalAccountID == "checking")
        #expect(update.originalMonth == "2026-05")
        #expect(update.draft.amountMinorUnits == -1299)
        #expect(update.draft.notes == "updated")
    }

    @Test func editingSubmitCanClearExistingCategory() async throws {
        let model = TransactionEditorViewModel(
            editing: ActualTransaction(
                id: "txn-1",
                account: "checking",
                date: "2026-06-14",
                amount: -1200,
                payee: nil,
                payeeName: "Corner Store",
                importedPayee: nil,
                category: "groceries",
                notes: nil,
                cleared: .bool(false)
            ),
            categoryName: "Groceries"
        )
        model.amountDigits = "1200"
        model.clearCategory()
        let repository = RecordingTransactionRepository()

        let saved = await model.submit(budgetID: "budget", repository: repository)

        #expect(saved)
        #expect(model.selectedCategoryName == "Uncategorized")

        let update = try await repository.onlyUpdate()
        #expect(update.draft.categoryID == nil)
    }

    @Test func splitSubmitWaitsForBalanceThenBuildsSplitDraft() async throws {
        let model = configuredModel()
        let repository = RecordingTransactionRepository()
        model.splitState.replaceChildren([
            Self.splitRow(id: "groceries", categoryID: "groceries", amount: -500),
            Self.splitRow(id: "household", categoryID: "household", amount: -600)
        ])

        #expect(!model.canSave)
        #expect(await model.submit(budgetID: "budget", repository: repository) == false)
        #expect(await repository.draftCount() == 0)

        model.autoDistributeSplitMismatch()

        #expect(model.splitState.splitTotalCents == -1234)
        #expect(model.canSave)
        #expect(await model.submit(budgetID: "budget", repository: repository))

        let draft = try await repository.onlyDraft()
        #expect(draft.categoryID == nil)
        #expect(draft.isParent)
        #expect(draft.splits.map(\.categoryID) == ["groceries", "household"])
        #expect(draft.splits.map(\.amountMinorUnits) == [-560, -674])
        #expect(draft.splits.map(\.payeeID) == [.value(nil), .value(nil)])
    }

    @Test func theCategoryUnderASplitReturnsOnlyWhenEveryLineIsRemoved() {
        let model = configuredModel()
        let groceries = TransactionEditorCategoryOption(id: "groceries", title: "Groceries", amount: nil, valueText: nil)
        model.selectCategory(groceries)
        model.beginSplit()

        model.removeSplit(rowID: model.splitRows[0].id)

        #expect(model.isSplit)
        #expect(model.selectedCategoryID == nil)

        model.removeSplit(rowID: model.splitRows[0].id)

        #expect(!model.isSplit)
        #expect(model.selectedCategoryID == "groceries")
        #expect(model.selectedCategoryName == "Groceries")

        // A transfer payee keeps the split, and the category under it returns where one applies.
        let toTracking = ActualPayee(id: "to-tracking", name: "Brokerage", category: nil, transferAccount: "tracking")
        model.accounts = [
            ActualAccount(id: "checking", name: "Checking", offbudget: false, closed: false),
            ActualAccount(id: "tracking", name: "Brokerage", offbudget: true, closed: false)
        ]
        model.payees = [toTracking]
        model.beginSplit()
        model.selectPayee(toTracking)

        #expect(model.splitRows.map(\.payeeID) == ["to-tracking", "to-tracking"])
        #expect(model.splitRows.map(\.categoryID) == ["groceries", "groceries"])

        model.removeSplit(rowID: model.splitRows[0].id)
        model.removeSplit(rowID: model.splitRows[0].id)

        #expect(!model.isSplit)
        #expect(model.selectedCategoryID == "groceries")
    }

    @Test func splitRowRemovalKeepsRemainingSplitWhenMoreThanTwoCategories() {
        let model = configuredModel()
        model.splitState.replaceChildren([
            Self.splitRow(id: "groceries", categoryID: "groceries", amount: -400),
            Self.splitRow(id: "household", categoryID: "household", amount: -400),
            Self.splitRow(id: "utilities", categoryID: "utilities", amount: -434)
        ])

        #expect(model.splitState.canRemoveSplitRow)

        model.removeSplit(rowID: "utilities")

        #expect(model.splitRows.map(\.categoryID) == ["groceries", "household"])
    }

    @Test func loadingSplitDoesNotFillParentPayeeFromImportedSource() {
        let model = TransactionEditorViewModel(
            editing: ActualTransaction(
                id: "parent",
                account: "checking",
                date: "2026-06-14",
                amount: -5000,
                payee: nil,
                payeeName: nil,
                importedPayee: "imported-source",
                category: nil,
                notes: nil,
                cleared: .bool(false),
                subtransactions: [
                    ActualTransaction(
                        id: "child-1",
                        account: "checking",
                        date: "2026-06-14",
                        amount: -2500,
                        payee: nil,
                        payeeName: nil,
                        importedPayee: nil,
                        category: nil,
                        notes: "no payee child",
                        cleared: .bool(false),
                        isChild: true,
                        parentID: "parent"
                    ),
                    ActualTransaction(
                        id: "child-2",
                        account: "checking",
                        date: "2026-06-14",
                        amount: 0,
                        payee: "store",
                        payeeName: "Corner Store",
                        importedPayee: nil,
                        category: "groceries",
                        notes: nil,
                        cleared: .bool(false),
                        isChild: true,
                        parentID: "parent"
                    )
                ],
                isParent: true,
                error: SplitTransactionError(difference: -2500)
            )
        )

        #expect(model.isSplit)
        #expect(model.payeeName.isEmpty)
        #expect(model.splitRows.map(\.transactionID) == ["child-1", "child-2"])
        #expect(model.splitRows.map(\.amountMinorUnits) == [-2500, 0])
        #expect(model.splitRows.map(\.notes) == ["no payee child", nil])
        #expect(!model.canSave)
        model.autoDistributeSplitMismatch()
        #expect(model.canSave)
    }

    @Test func editingARowWithNoPayeeKeepsItPayeeLessDespiteImportedText() async throws {
        let transaction = ActualTransaction(
            id: "txn-imported",
            account: "checking",
            date: "2026-06-14",
            amount: -450,
            payee: nil,
            payeeName: nil,
            importedPayee: "SQ *COFFEE 1234",
            category: nil,
            notes: nil,
            cleared: .bool(false)
        )
        let rowText = TransactionRowSemantics.project(transaction, lookup: TransactionRowLookup()).payeeText
        #expect(rowText == TransactionRowSemantics.noPayeeText)
        let model = TransactionEditorViewModel(editing: transaction, payeeName: rowText, categoryName: "Uncategorized", categoryKind: .builtIn(.uncategorized))

        #expect(model.payeeName.isEmpty)
        #expect(model.selectedPayeeID == nil)
        #expect(model.selectedPayeeName == "Select Payee")

        model.amountDigits = "450"
        model.notes = "note only"
        let repository = RecordingTransactionRepository()
        #expect(await model.submit(budgetID: "budget", repository: repository))

        let update = try await repository.onlyUpdate()
        #expect(update.draft.payeeID == nil)
        #expect(update.draft.payeeName.isEmpty)
        #expect(update.draft.importedPayee == "SQ *COFFEE 1234")
        #expect(update.draft.notes == "note only")
    }

    @Test func editingExistingSplitPrefillsChildRows() {
        let model = TransactionEditorViewModel(
            editing: ActualTransaction(
                id: "parent",
                account: "checking",
                date: "2026-06-14",
                amount: -5000,
                payee: nil,
                payeeName: "Target",
                importedPayee: nil,
                category: nil,
                notes: nil,
                cleared: .bool(false),
                subtransactions: [
                    ActualTransaction(
                        id: "child-1",
                        account: "checking",
                        date: "2026-06-14",
                        amount: -2500,
                        payee: nil,
                        payeeName: nil,
                        importedPayee: nil,
                        category: "groceries",
                        notes: nil,
                        cleared: .bool(false),
                        isChild: true,
                        parentID: "parent"
                    ),
                    ActualTransaction(
                        id: "child-2",
                        account: "checking",
                        date: "2026-06-14",
                        amount: -2500,
                        payee: nil,
                        payeeName: nil,
                        importedPayee: nil,
                        category: "household",
                        notes: nil,
                        cleared: .bool(false),
                        isChild: true,
                        parentID: "parent"
                    )
                ],
                isParent: true
            )
        )

        #expect(model.isSplit)
        #expect(model.splitRows.map(\.transactionID) == ["child-1", "child-2"])
        #expect(model.splitRows.map { $0.amountFieldDigits(currency: .usd) } == ["2500", "2500"])
    }

    @Test func splitTransactionKeepsParentAndChildFlags() {
        let transaction = ActualTransaction(
            id: "parent",
            account: "checking",
            date: "2026-06-14",
            amount: -5000,
            payee: nil,
            payeeName: "Target",
            importedPayee: nil,
            category: nil,
            notes: nil,
            cleared: .bool(true),
            subtransactions: [
                ActualTransaction(
                    id: "child-1",
                    account: "checking",
                    date: "2026-06-14",
                    amount: -2500,
                    payee: nil,
                    payeeName: nil,
                    importedPayee: nil,
                    category: "groceries",
                    notes: nil,
                    cleared: nil,
                    isChild: true,
                    parentID: "parent"
                )
            ],
            isParent: true
        )

        #expect(transaction.isParent)
        #expect(transaction.subtransactions.count == 1)
        #expect(transaction.subtransactions.first?.isChild == true)
        #expect(transaction.subtransactions.first?.parentID == "parent")
    }

    @Test func doesNotSubmitInvalidDrafts() async {
        let repository = RecordingTransactionRepository()
        let missingEverything = TransactionEditorViewModel()
        #expect(await missingEverything.submit(budgetID: "budget", repository: repository) == false)

        let missingAmount = configuredModel()
        missingAmount.amountDigits = ""
        #expect(await missingAmount.submit(budgetID: "budget", repository: repository) == false)

        let missingAccount = configuredModel()
        missingAccount.selectedAccountID = nil
        #expect(await missingAccount.submit(budgetID: "budget", repository: repository) == false)

        #expect(await repository.draftCount() == 0)
    }

    /// Actual saves a transaction with no payee (OP-84).
    @Test func submitsADraftWithNoPayee() async {
        let repository = RecordingTransactionRepository()
        let noPayee = configuredModel()
        noPayee.payeeName = " "
        #expect(await noPayee.submit(budgetID: "budget", repository: repository))
        #expect(await repository.draftCount() == 1)
    }

    @Test func successfulSubmitTransitionsThroughRefetching() async {
        let model = configuredModel()
        let repository = RecordingTransactionRepository(pauseAfterDidCreate: true)

        let task = Task {
            await model.submit(budgetID: "budget", repository: repository)
        }

        await repository.waitForDidCreateFinished()

        #expect(model.submissionState == .refetching)

        await repository.resumeAfterDidCreate()

        #expect(await task.value == true)
        #expect(model.submissionState == .clean)
    }

    @Test func createFailureLeavesDraftRetryable() async {
        let model = configuredModel()
        let repository = RecordingTransactionRepository(createError: TestError("create failed"))

        let saved = await model.submit(budgetID: "budget", repository: repository)

        #expect(saved == false)
        #expect(model.submissionState == .failed("create failed"))
        #expect(model.errorMessage == "create failed")
        #expect(model.canSave)
    }

    @Test func refreshFailureLeavesDraftRetryable() async {
        let model = configuredModel()
        let repository = RecordingTransactionRepository(refreshError: TestError("refresh failed"))

        let saved = await model.submit(budgetID: "budget", repository: repository)

        #expect(saved == false)
        #expect(model.submissionState == .failed("refresh failed"))
        #expect(model.errorMessage == "refresh failed")
        #expect(model.canSave)
    }

    @Test func duplicateSubmitIsBlockedWhileSubmitting() async {
        let model = configuredModel()
        let repository = RecordingTransactionRepository(pauseBeforeDidCreate: true)

        let firstSubmit = Task {
            await model.submit(budgetID: "budget", repository: repository)
        }

        await repository.waitForPauseBeforeDidCreate()

        #expect(model.submissionState == .submitting)
        #expect(!model.isDismissible)
        #expect(await model.submit(budgetID: "budget", repository: repository) == false)
        #expect(await repository.draftCount() == 1)

        await repository.resumeBeforeDidCreate()

        #expect(await firstSubmit.value == true)
        #expect(model.submissionState == .clean)
        #expect(model.isDismissible)
    }

    @Test func rulePreviewAppliesSuggestedCategoryAndNotes() async throws {
        let model = configuredModel()
        model.selectedPayeeID = "target"
        model.payeeName = "Target"
        model.notes = "old note"
        let repository = RecordingTransactionRepository(
            rulePreview: TransactionRulePreview(
                categoryID: "groceries",
                notes: "rule note"
            )
        )

        await model.previewRules(budgetID: "budget", repository: repository)

        #expect(model.selectedCategoryID == "groceries")
        #expect(model.notes == "rule note")

        let draft = try await repository.onlyRulePreviewDraft()
        #expect(draft.accountID == "checking")
        #expect(draft.amountMinorUnits == -1234)
        #expect(draft.payeeID == "target")
        #expect(draft.payeeName == "Target")
        #expect(draft.notes == "old note")
    }

    @Test func unsupportedLocalFirstRulePreviewIsSilent() async {
        let model = configuredModel()
        model.selectedPayeeID = "target"
        model.payeeName = "Target"
        let repository = RecordingTransactionRepository(previewError: LocalFirstError.unsupportedWrite)

        await model.previewRules(budgetID: "budget", repository: repository)

        #expect(model.errorMessage == nil)
        #expect(model.selectedCategoryID == nil)
    }

    @Test func delayedRulePreviewDoesNotReplaceActiveSplitSelection() async {
        let model = configuredModel()
        model.selectedPayeeID = "target"
        model.payeeName = "Target"
        model.selectCategory(
            TransactionEditorCategoryOption(
                id: "groceries",
                title: "Groceries",
                amount: nil,
                valueText: nil
            )
        )
        let repository = RecordingTransactionRepository(
            rulePreview: TransactionRulePreview(categoryID: "household", notes: "rule note"),
            pausedRulePreviewPayeeNames: ["Target"]
        )

        let preview = Task {
            await model.previewRules(budgetID: "budget", repository: repository)
        }
        await repository.waitForRulePreviewPaused(payeeName: "Target")
        model.beginSplit()
        await repository.resumeRulePreview(payeeName: "Target")
        await preview.value

        #expect(model.isSplit)
        #expect(model.selectedCategoryID == nil)
        #expect(model.notes == "  weekly groceries  ")
    }

    @Test func delayedRulePreviewDoesNotApplyAfterBudgetChanges() async {
        let model = configuredModel()
        model.selectedPayeeID = "target"
        model.payeeName = "Target"
        let repository = RecordingTransactionRepository(
            rulePreview: TransactionRulePreview(categoryID: "groceries", notes: "rule note"),
            pausedRulePreviewPayeeNames: ["Target"]
        )
        var currentBudgetID = "budget"

        let preview = Task {
            await model.previewRules(
                budgetID: "budget",
                repository: repository,
                currentBudgetID: { currentBudgetID }
            )
        }
        await repository.waitForRulePreviewPaused(payeeName: "Target")
        currentBudgetID = "other"
        await repository.resumeRulePreview(payeeName: "Target")
        await preview.value

        #expect(model.selectedCategoryID == nil)
        #expect(model.notes == "  weekly groceries  ")
    }

    @Test func rulePreviewFeedsEnteredPayeeNameAsImportedPayeeForManualEntry() async throws {
        // Manually-added transactions have no real imported payee, but the rules
        // Actual creates when categorizing an imported transaction match on
        // `imported_payee`. The preview draft must feed the entered payee name as
        // the imported-payee text so those rules fire; the saved draft keeps nil.
        let model = TransactionEditorViewModel()
        model.kind = .spend
        model.amountDigits = "4999"
        model.selectedAccountID = "checking"
        model.payeeName = "1Password"
        model.selectedPayeeID = nil
        model.date = Self.date("2026-08-12")
        let repository = RecordingTransactionRepository(
            rulePreview: TransactionRulePreview(categoryID: "subscriptions", notes: nil)
        )

        await model.previewRules(budgetID: "budget", repository: repository)

        let previewDraft = try await repository.onlyRulePreviewDraft()
        #expect(previewDraft.payeeName == "1Password")
        #expect(previewDraft.importedPayee == "1Password")

        // The submitted transaction must not record a fake imported payee.
        #expect(await model.submit(budgetID: "budget", repository: repository))
        let savedDraft = try await repository.onlyDraft()
        #expect(savedDraft.importedPayee == nil)
    }

    @Test func rulePreviewKeepsRealImportedPayeeWhenEditingImportedTransaction() async throws {
        let model = TransactionEditorViewModel(
            editing: ActualTransaction(
                id: "txn-imp",
                account: "checking",
                date: "2026-08-12",
                amount: -4999,
                payee: "onepass",
                payeeName: "1Password",
                importedPayee: "1PASSWORD*SUBSCRIPTION",
                category: nil,
                notes: nil,
                cleared: .bool(false)
            )
        )
        model.amountDigits = "4999"
        let repository = RecordingTransactionRepository(
            rulePreview: TransactionRulePreview(categoryID: "subscriptions", notes: nil)
        )

        await model.previewRules(budgetID: "budget", repository: repository)

        let previewDraft = try await repository.onlyRulePreviewDraft()
        #expect(previewDraft.importedPayee == "1PASSWORD*SUBSCRIPTION")
    }

    @Test(arguments: [false, true])
    func newTransactionStartsAtTopOfAccountsWithoutReorderingThePicker(unreadableGroups: Bool) async throws {
        let fixtures = LocalFirstActualStoreTests()
        let groupSQL = unreadableGroups ? "CREATE TABLE account_groups (name TEXT);" : ""
        let bundle = try await fixtures.makeOpenedWritableStoreBundle(
            additionalFixtureSQL: "UPDATE accounts SET sort_order = 0 WHERE id = 'tracking'; \(groupSQL)"
        )
        let state = try fixtures.makeAppState(for: bundle)
        let model = TransactionEditorViewModel()
        await model.load(using: state, prefilledAccount: nil)
        #expect(model.errorMessage == nil)
        #expect(model.selectedAccountID == "checking")
        let tracking = try #require(model.accounts.first)
        #expect(tracking.id == "tracking")

        let savings = try #require(model.accounts.first { $0.id == "savings" })
        model.selectAccount(savings)
        await model.load(using: state, prefilledAccount: tracking)
        #expect(model.selectedAccountID == "savings")
    }

    @Test func applyRespectsPreferredAccountOrder() {
        let model = TransactionEditorViewModel()
        let accounts = [
            ActualAccount(id: "checking", name: "Checking", offbudget: false, closed: false),
            ActualAccount(id: "savings", name: "Savings", offbudget: false, closed: false),
            ActualAccount(id: "credit", name: "Credit Card", offbudget: false, closed: false)
        ]

        model.apply(
            TransactionEditorOptions(accounts: accounts, categories: [], categoryGroups: [], payees: []),
            loadedMonth: "2026-09",
            preferredAccountIDs: ["savings", "credit", "checking"]
        )

        #expect(model.accounts.map(\.id) == ["savings", "credit", "checking"])
    }

    @Test func applyPreservesOriginalOrderWhenNoPreference() {
        let model = TransactionEditorViewModel()
        let accounts = [
            ActualAccount(id: "checking", name: "Checking", offbudget: false, closed: false),
            ActualAccount(id: "savings", name: "Savings", offbudget: false, closed: false)
        ]

        model.apply(
            TransactionEditorOptions(accounts: accounts, categories: [], categoryGroups: [], payees: []),
            loadedMonth: "2026-09"
        )

        #expect(model.accounts.map(\.id) == ["checking", "savings"])
    }

    @Test func applyAppendsUnknownPreferredIDsAtEnd() {
        let model = TransactionEditorViewModel()
        let accounts = [
            ActualAccount(id: "checking", name: "Checking", offbudget: false, closed: false),
            ActualAccount(id: "savings", name: "Savings", offbudget: false, closed: false)
        ]

        model.apply(
            TransactionEditorOptions(accounts: accounts, categories: [], categoryGroups: [], payees: []),
            loadedMonth: "2026-09",
            preferredAccountIDs: ["savings", "deleted-account"]
        )

        #expect(model.accounts.map(\.id) == ["savings", "checking"])
    }

    @Test func successfulCategoryBalanceRefreshAppliesOptionsForCurrentMonth() async {
        let model = categoryBalanceModel()
        let repository = RecordingTransactionRepository(editorOptionsResult: categoryOptions("new", name: "New"))

        await model.refreshCategoryBalancesIfNeeded(budgetID: "budget", repository: repository)

        #expect(model.categories.compactMap(\.id) == ["new"])
        #expect(model.errorMessage == nil)
        #expect(model.isLoadingCategoryBalances == false)
    }

    @Test func cancelledCategoryBalanceRefreshDoesNotApplyOptionsOrError() async {
        let model = categoryBalanceModel(errorMessage: "Existing error")
        let repository = RecordingTransactionRepository(
            editorOptionsResult: categoryOptions("new", name: "New"),
            pausedEditorOptionsMonths: ["2026-06"]
        )
        let refresh = Task {
            await model.refreshCategoryBalancesIfNeeded(budgetID: "budget", repository: repository)
        }

        await repository.waitForEditorOptionsPaused(month: "2026-06")
        refresh.cancel()
        await repository.resumeEditorOptions(month: "2026-06")
        await refresh.value

        #expect(model.categories.compactMap(\.id) == ["old"])
        #expect(model.errorMessage == "Existing error")
        #expect(model.isLoadingCategoryBalances == false)
    }

    @Test func categoryBalanceRefreshDoesNotApplyOptionsAfterDateMonthChanges() async {
        let model = categoryBalanceModel(errorMessage: "Existing error")
        let repository = RecordingTransactionRepository(
            editorOptionsResult: categoryOptions("new", name: "New"),
            pausedEditorOptionsMonths: ["2026-06"]
        )
        let refresh = Task {
            await model.refreshCategoryBalancesIfNeeded(budgetID: "budget", repository: repository)
        }

        await repository.waitForEditorOptionsPaused(month: "2026-06")
        model.date = Self.date("2026-07-14")
        await repository.resumeEditorOptions(month: "2026-06")
        await refresh.value

        #expect(model.categories.compactMap(\.id) == ["old"])
        #expect(model.errorMessage == "Existing error")
        #expect(model.isLoadingCategoryBalances == false)
    }

    private func categoryBalanceModel(errorMessage: String? = nil) -> TransactionEditorViewModel {
        let model = TransactionEditorViewModel()
        model.date = Self.date("2026-06-14")
        model.errorMessage = errorMessage
        model.apply(categoryOptions("old", name: "Old"), loadedMonth: "2026-05")
        return model
    }

    private func categoryOptions(_ id: String, name: String) -> TransactionEditorOptions {
        TransactionEditorOptions(
            accounts: [],
            categories: [ActualCategory(id: id, name: name, isIncome: false, hidden: false, groupID: "group")],
            categoryGroups: [],
            payees: []
        )
    }
}
