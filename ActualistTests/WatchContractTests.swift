import Foundation
import Testing
@testable import Actualist

struct WatchEntryDraftTests {
    private let budget = WatchBudget.sample()
    private var options: WatchEntryOptions { budget.entry! }

    private func options(currency code: String) -> WatchEntryOptions {
        WatchEntryOptions(currencyCode: code, defaultAccountID: "checking", payees: options.payees, incomeCategories: [])
    }

    @Test(arguments: [
        ("USD", [1, 2, 5, 0], 1_250, 125), ("JPY", [1, 5, 0, 0], 150_000, 15_000), ("", [0, 0, 7], 7, 0)
    ])
    func digitsShiftInFromTheRight(code: String, digits: [Int], typed: Int, afterDelete: Int) {
        var draft = WatchEntryDraft(options: options(currency: code))
        digits.forEach { draft.append(digit: $0) }
        #expect(draft.minorUnits == typed)
        draft.deleteLastDigit()
        #expect(draft.minorUnits == afterDelete)
    }

    /// `Int` is 32 bits on older watches, so no typed amount may pass this limit.
    @Test(arguments: ["USD", "JPY"])
    func aDigitPastTheLimitIsIgnored(code: String) {
        var draft = WatchEntryDraft(options: options(currency: code))
        for _ in 0..<20 { draft.append(digit: 9) }
        #expect(draft.minorUnits > WatchEntryDraft.maximumMinorUnits / 11)
        #expect(draft.minorUnits <= WatchEntryDraft.maximumMinorUnits)
        #expect(draft.minorUnits % draft.currency.minorUnitsPerTypedDigit == 0)
    }

    @Test func aPayeeSuggestsItsCategoryUntilOneIsChosen() {
        var draft = WatchEntryDraft(options: options)
        draft.choosePayee(options.payees[0])
        #expect(draft.categoryID == "groceries")
        draft.choosePayee(options.payees[3])
        #expect(draft.categoryID == nil)
        draft.chooseCategory("rent")
        draft.namePayee("blue door CAFE ", options: options)
        #expect(draft.payee == .saved(options.payees[1]))
        #expect(draft.categoryID == "rent")
        // An expense category means nothing on income.
        draft.direction = .income
        #expect(draft.categoryID == nil)
    }

    @Test func requestCarriesWhatTheReviewShowed() throws {
        var draft = WatchEntryDraft(options: options, categoryID: "groceries")
        #expect(draft.request(budget: budget) == nil)
        draft.append(digit: 5)
        draft.namePayee("  New Place ", options: options)
        let zone = try #require(TimeZone(identifier: "Asia/Tokyo"))
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let request = try #require(draft.request(budget: budget, now: now, timeZone: zone))
        #expect(request.amountMinorUnits == 5)
        #expect(request.payeeID == nil)
        #expect(request.payeeName == "New Place")
        #expect(request.categoryID == "groceries")
        #expect(request.accountID == "checking")
        #expect(request.budgetID == budget.id)
        #expect(request.timeZoneIdentifier == "Asia/Tokyo")
        draft.accountID = "fund"
        #expect(try #require(draft.request(budget: budget)).categoryID == nil)
    }
}

struct WatchOutboxTests {
    private func request() -> WatchTransactionRequest {
        WatchTransactionRequest(
            id: UUID(), budgetID: "sample", budgetFileID: nil, direction: .expense, amountMinorUnits: 1_250, accountID: nil,
            payeeID: nil, payeeName: "Cafe", categoryID: nil, createdAt: Date(), timeZoneIdentifier: "GMT"
        )
    }

    @Test func anEntryStaysUntilItIsSavedOrDiscarded() {
        let first = request(), second = request()
        var outbox = WatchOutbox()
        outbox.add(first, amountText: "$12.50", title: "Cafe")
        outbox.add(first, amountText: "$12.50", title: "Cafe")
        outbox.add(second, amountText: "$12.50", title: "Cafe")
        #expect(outbox.waiting == [first, second])

        outbox.apply(.init(requestID: first.id, outcome: .postponed("Busy")))
        #expect(outbox.waiting == [first, second])
        outbox.apply(.init(requestID: first.id, outcome: .refused("Closed")))
        #expect(outbox.waiting == [second])
        #expect(outbox.entries.first?.status == .refused("Closed"))
        outbox.retry(first.id)
        #expect(outbox.waiting == [first, second])

        // A second answer for an entry that already left changes nothing.
        outbox.apply(.init(requestID: first.id, outcome: .saved(categoryName: nil)))
        outbox.apply(.init(requestID: first.id, outcome: .refused("Late")))
        #expect(outbox.waiting == [second])
        outbox.discard(second.id)
        #expect(outbox.entries.isEmpty)
    }

    @Test func savedFilesSurviveARelaunch() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = WatchFileStore(directoryURL: directory)
        #expect(store.loadState() == nil)
        #expect(try store.loadOutbox() == WatchOutbox())
        var outbox = WatchOutbox()
        outbox.add(request(), amountText: "$12.50", title: "Cafe")
        let state = WatchBudgetState.sample(now: Date(timeIntervalSince1970: 1_800_000_000))
        try store.save(outbox)
        try store.save(state)
        #expect(try store.loadOutbox() == outbox)
        #expect(store.loadState() == state)
    }
}

struct WatchMessageTests {
    @Test func everyKindRoundTrips() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let request = WatchTransactionRequest(
            id: UUID(), budgetID: "sample", budgetFileID: nil, direction: .income, amountMinorUnits: 1, accountID: "a",
            payeeID: "p", payeeName: "P", categoryID: "c", createdAt: now, timeZoneIdentifier: "GMT"
        )
        let messages: [WatchMessage] = [
            .state(.sample(now: now)), .refresh, .transaction(request),
            .result(.init(requestID: request.id, outcome: .saved(categoryName: "C"))),
            .result(.init(requestID: request.id, outcome: .refused("No"))),
            .result(.init(requestID: request.id, outcome: .postponed("Later")))
        ]
        for message in messages {
            let dictionary = try message.dictionary()
            // WatchConnectivity accepts property-list values only.
            #expect(PropertyListSerialization.propertyList(dictionary, isValidFor: .binary))
            #expect(WatchMessage(dictionary: dictionary) == message)
        }
    }

    @Test func messagesFromAnotherVersionAreIgnored() throws {
        #expect(WatchMessage(dictionary: [:]) == nil)
        #expect(WatchMessage(dictionary: ["kind": "future", "body": Data()]) == nil)
        #expect(WatchMessage(dictionary: ["kind": "state", "body": Data([1, 2, 3])]) == nil)
    }

    @Test(arguments: [WatchDeepLink.log, .category(id: "a b/c"), .page(.accounts)])
    func deepLinksRoundTrip(link: WatchDeepLink) {
        #expect(WatchDeepLink(link.url) == link)
        #expect(WidgetDeepLink.parse(link.url) == nil)
    }
}
