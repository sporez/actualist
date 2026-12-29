import PDFKit
import SwiftUI
import Testing
import UIKit
@testable import Actualist

@MainActor
struct RegisterScreenshotTests {
    /// The protocol requirement is optional, so a method whose name drifts
    /// still compiles and iOS never calls it.
    @Test func answersTheSystemScreenshotRequest() {
        #expect(RegisterScreenshotCoordinator().responds(to: #selector(
            (any UIScreenshotServiceDelegate).screenshotService(_:generatePDFRepresentationWithCompletion:)
        )))
    }

    @Test(arguments: [100, 300, 1_000])
    func drawsEveryRowOnceInOrderOnOnePage(count: Int) async throws {
        // Seven rows a day, so days start and end inside the sections drawn in one turn.
        let names = (0..<count).map { String(format: "Payee%04d", $0) }
        let rows = names.enumerated().map { index, name in
            Self.row(name, date: ActualDateOnly.shiftedDayID("2026-12-29", byDays: -(index / 7)) ?? "", payee: name)
        }
        let page = try #require(await RegisterScreenshotPage.make(Self.snapshot(rows)) { true })

        let document = try #require(PDFDocument(data: page.pdf))
        #expect(document.pageCount == 1)
        let box = try #require(document.page(at: 0)).bounds(for: .mediaBox)
        #expect(box.width == 402)
        #expect(box.contains(page.visibleRect))
        #expect(document.string?.matches(of: /Payee\d{4}/).map { String($0.output) } == names)
    }

    @Test func sampleValuesLeaveNoRealValueInThePDF() async throws {
        let real = [
            "RealAccount", "RealBadge", "RealPayee", "RealCategory", "RealNote", "RealImport",
            "4,321.09", "8,765.43", "13,086.52", "1,357.91"
        ]
        let split = ActualTransaction(
            id: "split", account: "a", date: "2026-12-28", amount: -876_543, payee: nil, payeeName: "RealPayee",
            importedPayee: "RealImport", category: nil, notes: "RealNote", cleared: true,
            isParent: true, error: SplitTransactionError(difference: -135_791)
        )
        let rows = [Self.row("plain", date: "2026-12-29", payee: "RealPayee", amount: -432_109), split]
        for scope in [TransactionFeedScope.account(Self.account), .spending] {
            let plain = try #require(await RegisterScreenshotPage.make(Self.snapshot(rows, scope: scope)) { true })
            let shown = Self.contents(of: plain.pdf)
            #expect(shown.contains("RealPayee") && shown.contains("4,321.09") && shown.contains("1,357.91"))

            let sampled = try #require(await RegisterScreenshotPage.make(
                Self.snapshot(rows, scope: scope, sampleValues: true)
            ) { true })
            let hidden = Self.contents(of: sampled.pdf)
            #expect(hidden.contains("Sample Values on"))
            #expect(real.filter(hidden.contains).isEmpty)
        }
    }

    @Test func aChangeWhileDrawingGivesNoPage() async {
        let rows = (0..<100).map { Self.row("row-\($0)", date: "2026-12-29") }
        var turns = 0
        let page = await RegisterScreenshotPage.make(Self.snapshot(rows)) {
            turns += 1
            return turns < 8
        }
        #expect(page == nil)
        #expect(turns == 8)
    }

    @Test func offersOnlyTheRegisterOnScreenAndChangesNothing() async throws {
        let fixtures = LocalFirstActualStoreTests()
        let bundle = try await fixtures.makeOpenedWritableStoreBundle(additionalFixtureSQL: """
            INSERT INTO transactions (id, acct, date, amount, tombstone, notes, cleared) VALUES
                ('older', 'checking', 20260701, 456, 0, 'OlderNote', 1), ('other', 'savings', 20260702, 123, 0, 'OtherNote', 0);
            """)
        let state = try fixtures.makeAppState(for: bundle)
        state.selectedBudget = bundle.budget
        state.setupPhase = .ready
        state.settings.pendingNewTransactionIDsByAccount = ["group-1|checking": ["older"]]
        let pending = state.settings.pendingNewTransactionIDsByAccount
        let outbox = try await bundle.store.database?.pendingLocalSyncMessageCount()
        let window = RegisterScreenshotCoordinator()
        let visit = NotificationTransactionVisit()
        let model = AccountTransactionsViewModel(scope: .account(Self.account), searchDelay: .zero)
        let source = RegisterScreenshotSource()
        func show(_ model: AccountTransactionsViewModel, isEditing: Bool = false) {
            source.update(
                .init(style: .init(width: 402), isEditing: isEditing,
                      sessionGeneration: bundle.store.budgetSessionGeneration),
                model: model, visit: visit, appState: state
            )
        }
        func text(isClear: () -> Bool = { true }) async -> String? {
            await window.fullPage(of: source, isClear: isClear).map { Self.contents(of: $0.pdf) }
        }
        /// Draws with `change` happening after the first turn.
        func text(during change: () -> Void) async -> String? {
            var turns = 0
            return await text {
                turns += 1
                if turns == 2 { change() }
                return true
            }
        }

        // Mounted before anything loaded.
        show(model)
        window.attach(source)
        #expect(await text() == nil)
        let repository = state.transactionRepository
        await model.loadLocal(budgetID: "group-1", repository: repository)
        let all = try #require(await text())
        #expect(all.contains("123.45") && all.contains("OlderNote") && !all.contains("OtherNote"))

        // The filter's rows, then the search's.
        await model.selectFilter(.cleared, budgetID: "group-1", repository: repository)
        let cleared = try #require(await text())
        #expect(cleared.contains("OlderNote") && !cleared.contains("123.45"))
        await model.selectFilter(.all, budgetID: "group-1", repository: repository)
        model.searchTextDidChange("groceries", budgetID: "group-1", repository: repository)
        #expect(await text() == nil)
        await ObservedTestState { !model.isSearching }.wait()
        let found = try #require(await text())
        #expect(found.contains("123.45") && !found.contains("OlderNote"))

        // Drawing reviewed nothing and wrote nothing.
        #expect(state.settings.pendingNewTransactionIDsByAccount == pending)
        #expect(try await bundle.store.database?.pendingLocalSyncMessageCount() == outbox)

        // Selecting or reconciling, two registers at once, a category, a hidden register.
        show(model, isEditing: true)
        #expect(await text() == nil)
        show(model)
        let second = RegisterScreenshotSource()
        window.attach(second)
        #expect(await text() == nil)
        window.detach(second)
        #expect(await text() != nil)
        let category = AccountTransactionsViewModel(
            scope: .category(AccountTransactionsViewModelTests.categoryDetails)
        )
        show(category)
        #expect(await text() == nil)
        show(model)
        window.detach(source)
        #expect(await text() == nil)
        window.attach(source)

        // A sheet or the background, already there or arriving while the page is drawn.
        #expect(await text(isClear: { false }) == nil)
        var turns = 0
        #expect(await text(isClear: { turns += 1; return turns < 2 }) == nil)
        #expect(await text(during: { window.enteredBackground() }) == nil)
        // Another register, or this one starting to select, while the page is drawn.
        #expect(await text(during: { window.attach(second) }) == nil)
        window.detach(second)
        #expect(await text(during: { window.detach(source); window.attach(second) }) == nil)
        window.detach(second)
        window.attach(source)
        #expect(await text(during: { show(model, isEditing: true) }) == nil)
        show(model)
        #expect(await text(during: {}) != nil)

        // Sample Values turned on, then another opening of the budget, after the rows were read.
        let snapshot = try #require(source.snapshot())
        #expect(source.stillShows(snapshot))
        state.settings.randomizedDisplayValuesEnabled = true
        #expect(!source.stillShows(snapshot))
        state.settings.randomizedDisplayValuesEnabled = false
        try await fixtures.reopenSameBudget(bundle)
        #expect(!source.stillShows(snapshot))
        #expect(await text() == nil)
    }

    private static let account = ActualAccount(id: "checking", name: "RealAccount", offbudget: false, closed: false)

    private static func row(
        _ id: String, date: String, payee: String = "Payee", amount: Int = -1_250
    ) -> ActualTransaction {
        ActualTransaction(
            id: id, account: "a", date: date, amount: amount, payee: nil, payeeName: payee,
            importedPayee: "RealImport", category: "c", notes: "RealNote", cleared: true
        )
    }

    private static func snapshot(
        _ rows: [ActualTransaction],
        scope: TransactionFeedScope = .spending,
        sampleValues: Bool = false
    ) -> RegisterScreenshotSnapshot {
        let loaded = LoadedAccountTransactions(
            transactions: rows, balance: 1_308_652, accountNames: ["a": "RealBadge"],
            categoryNames: ["c": "RealCategory"], payeeNames: [:], transferPayeeIDs: [], reachedEnd: false,
            queryMetadata: TransactionQueryPageMetadata(
                totalMatchCount: rows.count, querySignature: TransactionFeedQuery.all.signature,
                matchingTransactionIDs: [], contributingTransactionIDs: [], attachedContextTransactionIDs: []
            ),
            runningBalanceSetting: true
        )
        return RegisterScreenshotSnapshot(
            opening: .init(budgetID: "budget", sessionGeneration: 1, showsSampleValues: sampleValues),
            scope: scope,
            display: AccountTransactionFeedProjection(
                scope: scope, loaded: loaded, activePage: loaded, statusFilter: .all, query: "",
                pendingNewTransactionIDs: [], privacyModeEnabled: sampleValues
            ).displayState,
            highlightsIncomeAmounts: true,
            style: .init(width: 402),
            visibleRect: CGRect(x: 0, y: 200, width: 402, height: 700)
        )
    }

    /// The page's text, the document's attributes and every readable byte.
    private static func contents(of pdf: Data) -> String {
        let document = PDFDocument(data: pdf)
        return [
            document?.string ?? "",
            String(describing: document?.documentAttributes ?? [:]),
            String(decoding: pdf, as: UTF8.self)
        ].joined(separator: "\n")
    }
}
