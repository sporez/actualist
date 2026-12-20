import Testing
@testable import Actualist

@MainActor
struct RootTransactionEditorPresenterTests {
    private let context = TransactionEditorSession.Context(budgetID: "budget", serverURL: "")

    @Test func openingRetainsShortcutInputAndRefusesReplacement() throws {
        let presenter = RootTransactionEditorPresenter()
        let prefill = ShortcutEditorPrefill(accountID: "checking", amountMinorUnits: 1234, payeeName: "Coffee", categoryName: "Dining", notes: "Original")
        #expect(presenter.present(context: context, prefill: prefill))
        let session = try #require(presenter.presentation)
        #expect(session.consumeInitialAmountAutofocus())
        #expect(!session.consumeInitialAmountAutofocus())
        session.model.notes = "Typed draft"
        session.model.isCleared = true
        #expect(!presenter.present(context: context))
        #expect(presenter.presentation === session)
        #expect(!session.consumeInitialAmountAutofocus())
        #expect(session.model.amountDigits == "1234")
        #expect(session.model.selectedAccountID == "checking")
        #expect(session.model.notes == "Typed draft")
        #expect(session.model.isCleared)
        presenter.presentation = nil
        #expect(presenter.present(context: context))
        let next = try #require(presenter.presentation)
        #expect(next.id != session.id)
        #expect(next.consumeInitialAmountAutofocus())
    }

    @Test func openingFeedbackIsConsumedOncePerActiveSession() {
        let session = TransactionEditorSession(context: context)
        #expect(session.consumePresentationFeedback())
        #expect(!session.consumePresentationFeedback())
        let next = TransactionEditorSession(context: context)
        #expect(next.consumePresentationFeedback())
        let invalidated = TransactionEditorSession(context: context)
        invalidated.invalidate()
        #expect(!invalidated.consumePresentationFeedback())
    }

    @Test func initialAmountAutofocusIsIndependentAndOnlyAvailableForActiveCreateSessions() {
        let session = TransactionEditorSession(context: context)
        #expect(session.consumePresentationFeedback())
        #expect(session.consumeInitialAmountAutofocus())
        #expect(!session.consumeInitialAmountAutofocus())
        #expect(!session.consumePresentationFeedback())

        let editedTransaction = ActualTransaction(
            id: "transaction",
            account: "checking",
            date: "2026-07-03",
            amount: -1000,
            payee: nil,
            payeeName: nil,
            importedPayee: nil,
            category: nil,
            notes: nil,
            cleared: nil
        )
        let edit = TransactionEditorSession(
            context: context,
            request: .edit(editedTransaction, payeeName: "Coffee", categoryName: "Dining")
        )
        #expect(!edit.consumeInitialAmountAutofocus())

        let invalidated = TransactionEditorSession(context: context)
        invalidated.invalidate()
        #expect(!invalidated.consumeInitialAmountAutofocus())
    }

    @Test func invalidatedSessionCannotBecomeCurrentAgain() {
        let session = TransactionEditorSession(context: context)
        #expect(session.isCurrent(context))
        let wrongBudget = session.isCurrent(TransactionEditorSession.Context(budgetID: "other", serverURL: ""))
        let wrongConnection = session.isCurrent(TransactionEditorSession.Context(budgetID: "budget", serverURL: "other"))
        #expect(wrongBudget == false)
        #expect(wrongConnection == false)
        session.invalidate()
        #expect(!session.isCurrent(context))
    }
}

extension RootTransactionEditorPresenterTests {
    @Test func initialRulePreviewRunsOnceAcrossRepeatedPreparation() async throws {
        let support = LocalFirstActualStoreTests()
        let bundle = try await support.makeOpenedWritableStoreBundle(additionalFixtureSQL: """
            CREATE TABLE rules (
                id TEXT PRIMARY KEY, stage TEXT, conditions TEXT, actions TEXT,
                conditions_op TEXT DEFAULT 'and', tombstone INTEGER DEFAULT 0
            );
            INSERT INTO rules VALUES (
                'initial-preview', NULL,
                '[{"field":"imported_payee","op":"contains","value":"Coffee","type":"string"}]',
                '[{"op":"append-notes","value":" reviewed"}]', 'and', 0
            );
            """)
        let state = try support.makeAppState(for: bundle)
        let presenter = RootTransactionEditorPresenter()
        #expect(presenter.present(using: state, prefill: .init(
            accountID: "checking", amountMinorUnits: 1234, payeeName: "Coffee", notes: "Draft"
        )))
        let session = try #require(presenter.presentation)
        await session.prepare(using: state)
        #expect(session.model.notes == "Draft reviewed")
        await session.prepare(using: state)
        #expect(session.model.notes == "Draft reviewed")
        #expect(session.model.amountDigits == "1234")
    }

    @Test func preparationRunsOnceAndRetainsCompleteSplitDraft() async throws {
        let support = LocalFirstActualStoreTests()
        let bundle = try await support.makeOpenedWritableStoreBundle()
        let state = try support.makeAppState(for: bundle)
        let presenter = RootTransactionEditorPresenter()
        #expect(presenter.present(using: state, prefill: .init(accountID: "checking", amountMinorUnits: 1234, payeeName: "Coffee")))
        let session = try #require(presenter.presentation)
        await session.prepare(using: state)
        session.model.notes = "Retained notes"
        session.model.isCleared = true
        session.model.selectAccount(try #require(session.model.accounts.first { $0.id == "savings" }))
        session.model.beginSplit()
        let row = try #require(session.model.splitRows.first)
        session.model.setSplitAmount(rowID: row.id, value: "1234")
        let rows = session.model.splitRows
        let date = session.model.date
        await session.prepare(using: state)
        #expect(session.model.notes == "Retained notes")
        #expect(session.model.isCleared)
        #expect(session.model.selectedAccountID == "savings")
        #expect(session.model.splitRows == rows)
        #expect(session.model.date == date)
        #expect(await session.submit(using: state))
        #expect(!session.consumeInitialAmountAutofocus())
        #expect(await session.submit(using: state) == false)
        let stored = try await bundle.store.transactions.transactionPage(budgetID: "group-1", scope: .account("savings"), query: TransactionFeedQuery(text: "Retained notes"), limit: 50, offset: 0)
        #expect(stored.transactions.count == 1)
    }

    @Test func invalidatedEditorCannotSaveAndPendingShortcutIsNotConsumed() async throws {
        let support = LocalFirstActualStoreTests()
        let bundle = try await support.makeOpenedWritableStoreBundle()
        let state = try support.makeAppState(for: bundle)
        let presenter = RootTransactionEditorPresenter()
        #expect(presenter.present(using: state, prefill: .init(accountID: "checking", amountMinorUnits: 1234, payeeName: "Coffee")))
        let session = try #require(presenter.presentation)
        await session.prepare(using: state)
        state.routeCoordinator.enqueue(.newTransaction(.init(notes: "Second request")))
        #expect(!presenter.consumeNewTransaction(using: state))
        #expect(state.routeCoordinator.pendingRoute != nil)
        try await support.reopenSameBudget(bundle)
        #expect(!session.isCurrent(TransactionEditorSession.Context(appState: state)))
        #expect(await session.submit(using: state) == false)
        presenter.reconcile(using: state)
        #expect(presenter.presentation == nil)
        #expect(state.routeCoordinator.pendingRoute != nil)
        #expect(!session.isCurrent(session.context))
        #expect(await session.submit(using: state) == false)
        #expect(try await bundle.store.pendingLocalSyncMessageCount(budgetID: "group-1") == 0)
        #expect(session.model.amountDigits == "1234")
    }
}
