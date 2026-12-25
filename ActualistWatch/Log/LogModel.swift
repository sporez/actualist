import Foundation
import Observation

/// One pass through the log screen: amount, payee, review, save.
@MainActor
@Observable
final class LogModel {
    enum Step: Hashable {
        case payee
        case review
        case category
        case account
    }

    enum Phase: Equatable {
        case editing
        case saving
        case finished(WatchClient.LogResult)
        case failed
    }

    let budget: WatchBudget
    let options: WatchEntryOptions
    var draft: WatchEntryDraft
    var path: [Step] = []
    private(set) var phase = Phase.editing
    /// Chosen once, so a second Save after a failure is still the same transaction.
    private let requestID = UUID()

    /// Nil when this budget does not take entries from the watch.
    init?(budget: WatchBudget?, categoryID: String?) {
        guard let budget, let options = budget.entry else { return nil }
        self.budget = budget
        self.options = options
        draft = WatchEntryDraft(options: options, categoryID: categoryID)
    }

    var categories: [WatchCategoryGroup] {
        draft.direction == .expense ? budget.categoryGroups : []
    }

    var accountName: String {
        budget.accounts.first { $0.id == draft.accountID }?.name ?? "Default"
    }

    var accountIsOffBudget: Bool {
        budget.accounts.contains { $0.id == draft.accountID && $0.isOffBudget }
    }

    var categoryName: String {
        guard let id = draft.categoryID else { return "Automatic" }
        return budget.categoryGroups.lazy.flatMap(\.categories).first { $0.id == id }?.name
            ?? options.incomeCategories.first { $0.id == id }?.name
            ?? "Automatic"
    }

    var signedAmountText: String {
        "\(draft.direction == .expense ? "-" : "+")\(draft.amountText)"
    }

    func toggleDirection() {
        draft.direction = draft.direction == .expense ? .income : .expense
    }

    func finishAmount() {
        guard draft.hasAmount else { return }
        path = [.payee]
    }

    func choose(payee: WatchEntryOptions.Payee?) {
        if let payee { draft.choosePayee(payee) } else { draft.clearPayee() }
        path = [.review]
    }

    func name(payee text: String) {
        draft.namePayee(text, options: options)
        path = [.review]
    }

    func choose(category id: String?) {
        draft.chooseCategory(id)
        path = [.review]
    }

    func choose(account id: String) {
        draft.accountID = id
        path = [.review]
    }

    /// Whether the watch still shows the real numbers of the budget this entry belongs to.
    func isAllowed(by state: WatchBudgetState?) -> Bool {
        state?.budget?.id == budget.id && state?.budget?.usesSampleValues == false
    }

    func save(with client: WatchClient) async {
        guard phase == .editing || phase == .failed, isAllowed(by: client.state), let request = draft.request(id: requestID, budget: budget) else { return }
        phase = .saving
        do {
            phase = .finished(try await client.log(
                request, amountText: signedAmountText, title: draft.payee?.name ?? categoryTitle
            ))
        } catch {
            phase = .failed
        }
    }

    #if DEBUG
    func finish(_ result: WatchClient.LogResult) { phase = .finished(result) }
    #endif

    private var categoryTitle: String {
        draft.categoryID == nil ? (draft.direction == .expense ? "Expense" : "Income") : categoryName
    }
}
