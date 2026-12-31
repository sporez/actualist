import Foundation
import Testing
@testable import Actualist

@MainActor
struct TransactionFilterWorkflowTests {
    nonisolated private static let day = TransactionQueryDay(rawValue: "2026-09-18")!
    nonisolated private static let otherDay = TransactionQueryDay(rawValue: "2026-10-01")!

    nonisolated private static let editableConditions: [TransactionQueryCondition] = [
        .date(TransactionQueryDateCondition(operation: .isOnOrAfter, day: day)),
        .range(.date(.init(first: otherDay, second: day))),
        .period(TransactionQueryPeriod(rawValue: "2026-09")!),
        .period(TransactionQueryPeriod(rawValue: "2026")!),
        .amount(.init(operation: .isLess, value: -5_000, direction: .signed)),
        .amount(.init(operation: .isGreater, value: 100_000, direction: .inflow)),
        .amount(.init(operation: .isApproximately, value: 1_050, direction: .outflow)),
        .range(.amount(.init(first: 500, second: -500), .signed)),
        .range(.amount(.init(first: 500, second: 0), .outflow)),
        .account(.oneOf(["checking", "savings"])),
        .account(.doesNotEqual("checking")),
        .name(.init(field: .account, operation: .matches, text: "^Every")),
        .accountOnBudget(false),
        .payee(.equals(nil)),
        .name(.init(field: .payee, operation: .contains, text: "café")),
        .category(.notOneOf(["groceries"])),
        .name(.init(field: .category, operation: .doesNotContain, text: "food")),
        .flag(.cleared, true),
        .flag(.reconciled, false),
    ]

    /// Every condition the editor shows comes back unchanged, and is stored and read back as Actual
    /// stores it; several on one field keep their own draft.
    @Test func everyEditableConditionSurvivesTheEditorAndASave() throws {
        let workflow = TransactionFilterWorkflow(conditions: Self.editableConditions, join: .or)
        #expect(workflow.preservedConditionSummaries.isEmpty)
        #expect(workflow.drafts.count == Self.editableConditions.count)
        let edited = try #require(workflow.validatedQueries())
        #expect(edited == Self.editableConditions)

        let stored = try JSONEncoder().encode(edited.compactMap(RuleCondition.init(savedQueryCondition:)))
        let reread = SavedTransactionFilter.project(
            id: "all", name: "all", rawConditionsJSON: String(decoding: stored, as: UTF8.self),
            conditionsOperation: "or", tombstone: false
        )
        #expect(reread.queryConditions == Self.editableConditions)
    }

    @Test func untouchedDraftsAddNoConditionAndEachAddedDraftAddsOne() throws {
        let workflow = TransactionFilterWorkflow()
        #expect(workflow.validatedQueries() == [])
        #expect(!workflow.canRemove(workflow.drafts[0]))

        workflow.addCondition(.payee)
        let payees = workflow.drafts.filter { $0.field == .payee }
        #expect(payees.count == 2)
        workflow.toggleSelection("market", in: payees[0].id)
        workflow.setNullSelection(in: payees[1].id, isSelected: true)
        #expect(workflow.validatedQueries() == [.payee(.oneOf(["market"])), .payee(.equals(nil))])

        workflow.removeCondition(payees[0].id)
        #expect(workflow.validatedQueries() == [.payee(.equals(nil))])
        #expect(!workflow.canRemove(payees[1]))

        // An added yes-or-no condition starts at yes. The field's own stays at any.
        workflow.addCondition(.cleared)
        #expect(workflow.drafts.filter { $0.field == .cleared }.map(\.flag) == [nil, true])
        #expect(workflow.validatedQueries() == [.payee(.equals(nil)), .flag(.cleared, true)])
    }

    @Test func amountsAreReadInTheBudgetsCurrencyAndDirection() throws {
        let workflow = TransactionFilterWorkflow()
        workflow.drafts[1].amount.isIncluded = true
        workflow.drafts[1].amount.operation = .isBetween
        workflow.drafts[1].amount.text = "1,000"
        #expect(workflow.validatedQueries() == nil)
        #expect(workflow.validationMessage == "Enter an amount.")

        // Actual offers no range for inflows and outflows, and compares them as positive amounts.
        workflow.drafts[1].amount.choose(.outflow)
        #expect(workflow.validationMessage == nil)
        #expect(!workflow.drafts[1].amount.offeredOperations.contains(.isBetween))
        workflow.drafts[1].amount.text = "-1,000.50"
        #expect(workflow.validatedQueries()
            == [.amount(.init(operation: .isEqual, value: 100_050, direction: .outflow))])
        workflow.drafts[1].amount.text = "abc"
        #expect(workflow.validatedQueries() == nil)
        #expect(workflow.validationMessage == "Enter a valid amount.")
    }

    @Test func choosingMonthAndYearKeepsARealDay() throws {
        var date = TransactionFilterDateDraft()
        let lastOfJanuary = try #require(TransactionQueryDay(rawValue: "2028-01-31"))
        date.date = try #require(TransactionFilterDateDraft.date(from: lastOfJanuary))
        date.month = 2
        date.year = 2027
        #expect(date.year == 2027)
        #expect(date.month == 2)
        #expect(date.years(now: date.date).first == 2032)
    }

    @Test func authoringNullUsesOnlyScalarEqualsOrNotEquals() throws {
        let workflow = TransactionFilterWorkflow()
        let category = workflow.drafts[4].id
        workflow.setNullSelection(in: category, isSelected: true)
        #expect(workflow.drafts[4].identifier.operation == .isEqual)

        workflow.drafts[4].identifier.operation = .isNotEqual
        #expect(workflow.validatedQueries() == [.category(.doesNotEqual(nil))])

        workflow.drafts[4].identifier.operation = .isOneOf
        #expect(workflow.validatedQueries() == nil)
        #expect(workflow.drafts[4].identifier.includesNull)
        #expect(workflow.validationMessage?.contains("Use “Is” or “Is not”") == true)
    }

    /// What the controls cannot show is kept as it was and named.
    @Test func unshowableConditionsArePreservedInsteadOfBroadeningTheQuery() throws {
        let conditions = SavedFilterCondition.stored(#"""
            [{"field":"account","op":"is","value":null}, {"field":"account","op":"oneOf","value":[" "]},
             {"field":"payee","op":"is","value":"\n"}, {"field":"category","op":"oneOf","value":[null,"retired-category"]},
             {"field":"amount","op":"is","value":10.5}, {"field":"amount","op":"gt","value":-100,"options":{"inflow":true}},
             {"field":"payee","op":"contains","value":""}]
            """#)
        #expect(conditions.count == 7)
        let workflow = TransactionFilterWorkflow(conditions: conditions, join: .or)
        #expect(workflow.preservedConditionSummaries.count == conditions.count)
        #expect(workflow.preservedConditionSummaries.contains { $0.contains("No category") })
        #expect(workflow.validatedConditions() == conditions)
    }

    /// Two conditions can say the same to Actualist and store different JSON. Editing or removing one
    /// leaves the other's alone, and an edit that is taken back is no edit.
    @Test func eachConditionKeepsItsOwnStoredDetailAndPlace() throws {
        let conditions = SavedFilterCondition.stored(#"""
            [{"field":"account","op":"onBudget","value":null,"type":"id"},
             {"field":"date","op":"is","value":"2026-09","type":"date","options":{"month":true}},
             {"field":"account","op":"onBudget","value":"abc","type":"id"},
             {"field":"cleared","op":"is","value":true,"type":"boolean"}]
            """#)
        let workflow = TransactionFilterWorkflow(conditions: conditions)
        func index(_ condition: Int) throws -> Int {
            try #require(workflow.drafts.firstIndex { $0.source?.id == conditions[condition].id })
        }
        workflow.drafts[try index(0)].identifier.operation = .isOffBudget
        workflow.drafts[try index(3)].flag = false
        workflow.addCondition(.reconciled)
        let edited = try #require(workflow.validatedConditions())
        #expect(edited.map(\.id).prefix(4) == conditions.map(\.id)[...])
        #expect(edited.map(\.query) == [
            .accountOnBudget(false), .period(TransactionQueryPeriod(rawValue: "2026-09")!), .accountOnBudget(true),
            .flag(.cleared, false), .flag(.reconciled, true),
        ])
        #expect(edited[1] == conditions[1] && edited[2] == conditions[2])

        workflow.drafts[try index(0)].identifier.operation = .isOnBudget
        workflow.drafts[try index(3)].flag = true
        #expect(workflow.validatedConditions()?.dropLast() == conditions[...])
        workflow.removeCondition(workflow.drafts[try index(0)].id)
        #expect(workflow.validatedConditions()?.dropLast() == conditions[1...])
    }

    @Test func invalidScalarDraftCannotApplyOrLoseAnySelectedID() {
        var applied = false
        let workflow = TransactionFilterWorkflow(onApply: { _, _ in applied = true })
        workflow.drafts[2].identifier.operation = .isEqual
        workflow.toggleSelection("checking", in: workflow.drafts[2].id)
        workflow.toggleSelection("savings", in: workflow.drafts[2].id)

        #expect(!workflow.apply())
        #expect(workflow.validationMessage == "Choose one account for this condition.")
        #expect(workflow.drafts[2].identifier.selectedIDs == ["checking", "savings"])
        #expect(!applied)
    }

    @Test func loadedClosedAccountOptionsRemainAvailableForSpendingFilters() async {
        let workflow = TransactionFilterWorkflow()
        let closed = ActualAccount(id: "closed-id", name: "Old Account", offbudget: false, closed: true)

        await workflow.loadOptions(
            budgetID: "budget",
            repository: AccountTransactionsRecordingRepository(),
            availableAccounts: [closed]
        ).value

        #expect(workflow.selectionSummary(for: workflow.drafts[2]) == "Any")
        #expect(workflow.optionsForSelection(in: workflow.drafts[2]) == [
            TransactionFilterOption(id: "closed-id", title: "Old Account (Closed)")
        ])
    }

    @Test func resetClearsTheDraftWithoutApplyingUntilApply() {
        var applied: ([TransactionQueryCondition], TransactionQueryJoin)?
        let workflow = TransactionFilterWorkflow(
            conditions: [.account(.equals("checking")), .payee(.equals("p"))],
            join: .or,
            onApply: { applied = ($0, $1) }
        )

        workflow.resetDraft()
        #expect(applied == nil)

        #expect(workflow.apply())
        #expect(applied?.0.isEmpty == true)
        #expect(applied?.1 == .and)
    }

    @Test func sameStructuredQueryAppendsItsNextPageButRejectsAChangedCondition() {
        let query = TransactionFeedQuery(
            status: .cleared,
            text: "market",
            conditions: [.category(.equals("groceries"))]
        )
        let nextQuery = query.replacingConditions(join: .and, conditions: [.category(.equals("utilities"))])
        let current = page(id: "first", query: query, nextOffset: 1)
        let sameQueryPage = page(id: "second", query: query, nextOffset: 2)
        let changedQueryPage = page(id: "stale", query: nextQuery, nextOffset: 2)

        #expect(current.appendingPage(sameQueryPage).transactions.compactMap(\.id) == ["first", "second"])
        #expect(current.appendingPage(changedQueryPage) == current)
    }

    @Test func queryReadSessionRejectsACompletionAfterBudgetChange() {
        let session = TransactionFeedReadSession()
        let query = TransactionFeedQuery(conditions: [.payee(.equals("market"))])
        let oldIdentity = TransactionFeedReadSession.Identity(
            budgetID: "old-budget", scope: .spending, query: query
        )
        let requestID = session.beginLocalRead(oldIdentity, hasCachedPage: false)
        let newIdentity = TransactionFeedReadSession.Identity(
            budgetID: "new-budget", scope: .spending, query: query
        )

        session.activate(newIdentity)
        session.finish(requestID, identity: oldIdentity)

        #expect(session.state.identity == newIdentity)
        #expect(session.state.phase == .idle)
        #expect(session.state.searchPage == nil)
    }

    @Test func theListNamesItsSavedFilterUntilItIsCleared() async throws {
        let filter = SavedTransactionFilter.project(
            id: "big", name: "Big Credits",
            rawConditionsJSON: #"[{"field":"payee","op":"is","value":"p"},{"field":"amount","op":"gt","value":100}]"#,
            conditionsOperation: "and", tombstone: false
        )
        let conditions = try #require(filter.queryConditions)
        let model = AccountTransactionsViewModel(scope: .spending)
        let repository = AccountTransactionsRecordingRepository()
        let stored = try #require(filter.filterConditions)
        func apply(_ conditions: [SavedFilterCondition], _ join: TransactionQueryJoin) async {
            await model.applyConditions(
                conditions, join: join, savedFilterID: "big", budgetID: "budget", repository: repository
            )
        }
        func title() -> String { SavedTransactionFilterPresentation.activeTitle(of: filter, filters: model.filterSelection) }

        model.searchText = " market "
        await model.selectFilter(.uncleared, budgetID: "budget", repository: repository)
        await model.applyStructuredConditions(
            [.category(.equals("old"))], join: .or, savedFilterID: "previous", budgetID: "budget", repository: repository
        )
        #expect(model.statusFilter == .uncleared)
        await model.selectSavedFilter(filter, budgetID: "budget", repository: repository)
        #expect(model.activeFeedQuery == TransactionFeedQuery(text: "market", conditions: conditions))
        #expect(model.searchText == " market ")
        #expect(model.activeSavedFilterID == "big")
        #expect(title() == "Big Credits")

        await model.selectFilter(.cleared, budgetID: "budget", repository: repository)
        #expect(model.statusFilter == .cleared)
        #expect(title() == "Big Credits (modified)")
        await model.selectFilter(.all, budgetID: "budget", repository: repository)
        #expect(title() == "Big Credits")
        await model.selectFilter(.cleared, budgetID: "budget", repository: repository)
        await apply(stored, .or)
        #expect(title() == "Big Credits (modified)")
        await apply([stored[0]], .and)
        #expect(title() == "Big Credits (modified)")
        await apply([], .and)
        #expect(model.activeSavedFilterID == nil)
        #expect(model.activeFeedQuery == TransactionFeedQuery(status: .cleared, text: "market"))
    }

    @Test func applyingStructuredConditionsPreservesOuterStatusAndSearchIdentity() async throws {
        let repository = AccountTransactionsRecordingRepository()
        let model = AccountTransactionsViewModel(scope: .spending, searchDelay: .zero)
        model.searchText = " market "
        await model.selectFilter(.cleared, budgetID: "budget", repository: repository)
        let conditions: [TransactionQueryCondition] = [.category(.equals("groceries"))]
        var applied: ([TransactionQueryCondition], TransactionQueryJoin)?
        let workflow = TransactionFilterWorkflow(conditions: conditions, join: .or, onApply: { applied = ($0, $1) })

        #expect(workflow.apply())
        let command = try #require(applied)
        await model.applyStructuredConditions(command.0, join: command.1, savedFilterID: nil, budgetID: "budget", repository: repository)

        #expect(model.activeFeedQuery.status == .cleared)
        #expect(model.activeFeedQuery.text == "market")
        #expect(model.activeFeedQuery.conditions == conditions)
        #expect(model.activeFeedQuery.conditionsJoin == .or)
    }

    @Test(arguments: [false, true])
    func dismissedOptionLoadCannotPublishLateSuccessOrCancellationError(fails: Bool) async throws {
        let repository = HeldTransactionOptionsRepository()
        let workflow = TransactionFilterWorkflow(conditions: [.payee(.equals("old-payee"))])
        let load = workflow.loadOptions(budgetID: "budget", repository: repository)
        try await repository.waitForOptionsRequest(1, tasks: [load])

        workflow.cancelLoading()
        if fails {
            repository.failOptionsRequest(1, error: CancellationError())
        } else {
            repository.finishOptionsRequest(1, with: options(payeeID: "late-payee"))
        }
        await load.value

        #expect(workflow.optionsForSelection(in: workflow.drafts[3]).map(\.id) == ["old-payee"])
        #expect(workflow.selectionSummary(for: workflow.drafts[3]) == "Unavailable (old-payee)")
        #expect(workflow.errorMessage == nil)
        #expect(!workflow.isLoading)
    }

    @Test func sameBudgetSupersedingOptionLoadRejectsLateOlderResult() async throws {
        let repository = HeldTransactionOptionsRepository()
        let workflow = TransactionFilterWorkflow(conditions: [.account(.equals("old-account"))])
        let first = workflow.loadOptions(budgetID: "budget", repository: repository)
        try await repository.waitForOptionsRequest(1, tasks: [first])

        workflow.configure(conditions: SavedFilterCondition.made([.account(.equals("new-account"))]), join: .or, onApply: { _, _ in })
        let second = workflow.loadOptions(budgetID: "budget", repository: repository)
        try await repository.waitForOptionsRequest(2, tasks: [first, second])
        repository.finishOptionsRequest(2, with: options(accountID: "new-account"))
        await second.value
        repository.finishOptionsRequest(1, with: options(accountID: "stale-account"))
        await first.value

        #expect(workflow.accounts.map(\.id) == ["new-account"])
        #expect(workflow.selectionSummary(for: workflow.drafts[2]) == "New Account")
        #expect(workflow.errorMessage == nil)
        #expect(!workflow.isLoading)
    }

    @Test func optionLoadFailureKeepsSelectionsAndRetryIsOwnedUntilCompletion() async throws {
        let repository = HeldTransactionOptionsRepository()
        let workflow = TransactionFilterWorkflow(conditions: [.category(.equals("missing-category"))])
        let first = workflow.loadOptions(budgetID: "budget", repository: repository)
        try await repository.waitForOptionsRequest(1, tasks: [first])
        repository.failOptionsRequest(1, error: FeedTestError("options unavailable"))
        await first.value

        #expect(workflow.errorMessage?.contains("options unavailable") == true)
        #expect(workflow.selectionSummary(for: workflow.drafts[4]) == "Unavailable (missing-category)")

        let retry = workflow.loadOptions(
            budgetID: "budget",
            repository: repository,
            availableAccounts: []
        )
        try await repository.waitForOptionsRequest(2, tasks: [retry])
        repository.finishOptionsRequest(2, with: options(categoryID: "groceries"))
        await retry.value

        #expect(workflow.errorMessage == nil)
        #expect(workflow.selectionSummary(for: workflow.drafts[4]) == "Unavailable (missing-category)")
        #expect(workflow.optionsForSelection(in: workflow.drafts[4]).map(\.id) == ["groceries", "missing-category"])
    }

    @Test func reconfigurationClearsPriorBudgetOptionsAndSearch() async throws {
        let repository = HeldTransactionOptionsRepository()
        let workflow = TransactionFilterWorkflow()
        let load = workflow.loadOptions(budgetID: "old-budget", repository: repository)
        try await repository.waitForOptionsRequest(1, tasks: [load])
        repository.finishOptionsRequest(1, with: options(accountID: "old-account"))
        await load.value
        workflow.optionSearchText = "New"
        #expect(workflow.visibleOptions(in: workflow.drafts[2]).map(\.id) == ["old-account"])

        workflow.configure(conditions: SavedFilterCondition.made([.account(.equals("missing"))]), join: .and, onApply: { _, _ in })
        #expect(workflow.optionSearchText.isEmpty)
        #expect(workflow.accounts.isEmpty)
        #expect(workflow.visibleOptions(in: workflow.drafts[2]) == [
            TransactionFilterOption(id: "missing", title: "Unavailable (missing)", isUnavailable: true)
        ])
        workflow.optionSearchText = "No match"
        #expect(workflow.visibleOptions(in: workflow.drafts[2]).isEmpty)
    }

    @Test func cancelledCallerCannotSupersedeTheCurrentOptionLoad() async throws {
        let repository = HeldTransactionOptionsRepository()
        let workflow = TransactionFilterWorkflow()
        let current = workflow.loadOptions(budgetID: "budget", repository: repository)
        try await repository.waitForOptionsRequest(1, tasks: [current])
        let mayStart = TestLatch()
        let obsolete = Task { @MainActor in
            await mayStart.wait()
            await workflow.loadOptions(budgetID: "budget", repository: repository).value
        }
        obsolete.cancel()
        mayStart.trip()
        await obsolete.value
        #expect(repository.optionsRequestCount == 1)
        #expect(workflow.isLoading)
        repository.finishOptionsRequest(1, with: options(accountID: "current"))
        await current.value
        #expect(workflow.accounts.map(\.id) == ["current"])
    }

    private func options(
        accountID: String? = nil,
        payeeID: String? = nil,
        categoryID: String? = nil
    ) -> TransactionEditorOptions {
        TransactionEditorOptions(
            accounts: accountID.map { [ActualAccount(id: $0, name: "New Account", offbudget: false, closed: false)] } ?? [],
            categories: categoryID.map { [ActualCategory(id: $0, name: "Groceries", isIncome: false, hidden: false, groupID: nil)] } ?? [],
            categoryGroups: [],
            payees: payeeID.map { [ActualPayee(id: $0, name: "Late Payee", category: nil, transferAccount: nil)] } ?? []
        )
    }

    private func page(id: String, query: TransactionFeedQuery, nextOffset: Int) -> LoadedAccountTransactions {
        LoadedAccountTransactions(
            transactions: [ActualTransaction(
                id: id, account: "checking", date: "2026-09-01", amount: -100,
                payee: nil, payeeName: nil, importedPayee: nil, category: nil, notes: nil,
                cleared: nil
            )],
            balance: nil,
            categoryNames: [:],
            payeeNames: [:],
            transferPayeeIDs: [],
            reachedEnd: false,
            nextOffset: nextOffset,
            queryMetadata: TransactionQueryPageMetadata(
                totalMatchCount: 2,
                querySignature: query.signature,
                matchingTransactionIDs: [id],
                contributingTransactionIDs: [id],
                attachedContextTransactionIDs: []
            )
        )
    }
}

@MainActor
private final class HeldTransactionOptionsRepository: AccountTransactionsRecordingRepository {
    private(set) var optionsRequestCount = 0
    private var requestStarted: [Int: TestLatch] = [:]
    private var requestContinuations: [Int: CheckedContinuation<TransactionEditorOptions, any Error>] = [:]
    private var isClosed = false

    override func editorOptions(budgetID: String, month: String) async throws -> TransactionEditorOptions {
        guard !isClosed else { throw CancellationError() }
        optionsRequestCount += 1
        let request = optionsRequestCount
        // Ignore cancellation intentionally, then release and await the obsolete load.
        return try await withCheckedThrowingContinuation {
            requestContinuations[request] = $0
            requestStarted[request]?.trip()
        }
    }

    func waitForOptionsRequest(_ request: Int, tasks: [Task<Void, Never>]) async throws {
        if optionsRequestCount >= request { return }
        let latch = requestStarted[request] ?? TestLatch()
        requestStarted[request] = latch
        do {
            try await latch.waitOrThrow(timeoutError: FeedTestError("Filter options request did not start"))
        } catch {
            isClosed = true
            tasks.forEach { $0.cancel() }
            let pending = Array(requestContinuations.values)
            requestContinuations.removeAll()
            pending.forEach { $0.resume(throwing: CancellationError()) }
            for task in tasks { await task.value }
            throw error
        }
    }

    func finishOptionsRequest(_ request: Int, with options: TransactionEditorOptions) {
        requestContinuations.removeValue(forKey: request)?.resume(returning: options)
    }

    func failOptionsRequest(_ request: Int, error: any Error) {
        requestContinuations.removeValue(forKey: request)?.resume(throwing: error)
    }

    /// The picker date is built at noon, so the day survives a zone whose
    /// midnight is skipped by DST (Decision Register D3).
    @Test func filterDayRoundTripsAtNoonOnDSTChangeDays() throws {
        let cases: [(zone: String, day: String)] = [
            ("America/Sao_Paulo", "2018-11-04"),
            ("America/Santiago", "2022-09-11"),
            ("America/Havana", "2024-03-10"),
            ("Africa/Cairo", "2024-04-26"),
            ("America/New_York", "2026-03-08"),
            ("Pacific/Kiritimati", "2026-03-15"),
            ("Pacific/Pago_Pago", "2026-03-15"),
        ]
        for item in cases {
            let zone = try #require(TimeZone(identifier: item.zone))
            let day = try #require(TransactionQueryDay(rawValue: item.day))
            let date = try #require(TransactionFilterDateDraft.date(from: day, timeZone: zone))
            let hour = ActualDateOnly.calendar(timeZone: zone).component(.hour, from: date)
            #expect(hour == 12, "\(item.zone) \(item.day)")
            #expect(TransactionFilterDateDraft.day(for: date, timeZone: zone) == day, "\(item.zone) \(item.day)")
        }
    }
}
