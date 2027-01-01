import Foundation
import Observation

struct TransactionFilterOption: Identifiable, Hashable {
    let id: String
    let title: String
    var isUnavailable = false
}

/// The filter editor's conditions and the names its pickers offer. The same
/// editor edits the filters on a transaction list and a saved filter.
@MainActor
@Observable
final class TransactionFilterWorkflow {
    typealias ApplyHandler = (TransactionFilterDraft) -> Void

    var conditionsJoin: TransactionQueryJoin = .and
    /// One draft per field, in field order, plus any further condition on the same field after it.
    var drafts = TransactionFilterField.allCases.map(TransactionFilterConditionDraft.init(field:)) {
        didSet { validationMessage = nil }
    }
    /// Whether the list's Uncategorized scope is still there. It can be removed, not edited.
    private(set) var isUncategorized = false
    private(set) var accounts: [TransactionFilterOption] = []
    private(set) var payees: [TransactionFilterOption] = []
    private(set) var categories: [TransactionFilterOption] = []
    private(set) var categoryGroups: [TransactionFilterOption] = []
    private(set) var isLoading = false
    private(set) var errorMessage: String?
    private(set) var validationMessage: String?
    var optionSearchText = ""

    /// The conditions the editor opened with, in their order, less those a reset dropped.
    private var seededConditions: [SavedFilterCondition] = []
    /// Those the controls cannot show. They stay as they are.
    private var preservedConditions: [SavedFilterCondition] = []
    /// What the editor opened with. Applying the same again changes nothing.
    private var seed = TransactionFilterDraft()
    private var currency: BudgetCurrency = .usd
    @ObservationIgnored private var loadGeneration = OperationGeneration()
    @ObservationIgnored private var optionLoadTask: Task<Void, Never>?
    @ObservationIgnored private var onApply: ApplyHandler = { _ in }

    var preservedConditionSummaries: [String] { preservedConditions.map { conditionSummary($0.query) } }

    init(
        _ draft: TransactionFilterDraft = TransactionFilterDraft(),
        currency: BudgetCurrency = .usd,
        onApply: @escaping ApplyHandler = { _ in }
    ) {
        configure(draft, currency: currency, onApply: onApply)
    }

    func configure(
        _ draft: TransactionFilterDraft,
        currency: BudgetCurrency = .usd,
        onApply: @escaping ApplyHandler
    ) {
        cancelLoading()
        self.onApply = onApply
        self.currency = currency
        resetDraft()
        seed = draft
        conditionsJoin = draft.join
        isUncategorized = draft.isUncategorized
        accounts = []
        payees = []
        categories = []
        categoryGroups = []
        optionSearchText = ""
        hydrate(draft.conditions)
    }

    @discardableResult
    func loadOptions(
        budgetID: String,
        repository: any TransactionRepositoryProtocol,
        categoryRepository: any BudgetCategoryLifecycleRepositoryProtocol,
        availableAccounts: [ActualAccount]? = nil
    ) -> Task<Void, Never> {
        guard !Task.isCancelled else { return Task {} }
        optionLoadTask?.cancel()
        let generation = loadGeneration.begin()
        isLoading = true
        errorMessage = nil
        let task = Task { [weak self] in
            guard let self, !Task.isCancelled else { return }
            await self.performOptionsLoad(
                generation: generation,
                budgetID: budgetID,
                repository: repository,
                categoryRepository: categoryRepository,
                availableAccounts: availableAccounts
            )
        }
        optionLoadTask = task
        return task
    }

    func cancelLoading() {
        loadGeneration.begin()
        optionLoadTask?.cancel()
        optionLoadTask = nil
        isLoading = false
    }

    // MARK: - Conditions

    func addCondition(_ field: TransactionFilterField) {
        var draft = TransactionFilterConditionDraft(field: field)
        draft.date.isIncluded = true
        draft.amount.isIncluded = true
        draft.flag = true
        insert(draft)
    }

    func canRemove(_ draft: TransactionFilterConditionDraft) -> Bool {
        drafts.count { $0.field == draft.field } > 1
    }

    func removeCondition(_ id: TransactionFilterConditionDraft.ID) {
        guard let index = drafts.firstIndex(where: { $0.id == id }), canRemove(drafts[index]) else { return }
        drafts.remove(at: index)
    }

    func draft(_ id: TransactionFilterConditionDraft.ID) -> TransactionFilterConditionDraft? {
        drafts.first { $0.id == id }
    }

    func toggleSelection(_ optionID: String, in id: TransactionFilterConditionDraft.ID) {
        guard let index = drafts.firstIndex(where: { $0.id == id }) else { return }
        drafts[index].identifier.toggle(optionID)
    }

    func setNullSelection(in id: TransactionFilterConditionDraft.ID, isSelected: Bool) {
        guard let index = drafts.firstIndex(where: { $0.id == id }), drafts[index].field != .account else { return }
        drafts[index].identifier.setIncludesNull(isSelected)
    }

    // MARK: - Options

    func optionsForSelection(in draft: TransactionFilterConditionDraft) -> [TransactionFilterOption] {
        let options = options(in: draft.field)
        let availableIDs = Set(options.map(\.id))
        let unavailable = draft.identifier.selectedIDs.subtracting(availableIDs).map {
            TransactionFilterOption(id: $0, title: "Unavailable (\($0))", isUnavailable: true)
        }
        return (options + unavailable).sorted(by: optionOrder)
    }

    func visibleOptions(in draft: TransactionFilterConditionDraft) -> [TransactionFilterOption] {
        let query = optionSearchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let options = optionsForSelection(in: draft)
        guard !query.isEmpty else { return options }
        return options.filter { $0.title.localizedCaseInsensitiveContains(query) }
    }

    func beginOptionSelection() {
        optionSearchText = ""
    }

    func selectionSummary(for draft: TransactionFilterConditionDraft) -> String {
        var labels = draft.identifier.selectedIDs.sorted().map { optionTitle(for: $0, in: draft.field) }
        if draft.identifier.includesNull { labels.append("No \(draft.field.name)") }
        guard !labels.isEmpty else { return "Any" }
        if labels.count > 2 {
            return "\(labels.prefix(2).joined(separator: ", ")) +\(labels.count - 2)"
        }
        return labels.joined(separator: ", ")
    }

    private func optionTitle(for id: String, in field: TransactionFilterField) -> String {
        options(in: field).first(where: { $0.id == id })?.title ?? "Unavailable (\(id))"
    }

    // MARK: - Result

    func apply() -> Bool {
        guard let conditions = validatedConditions() else { return false }
        let draft = TransactionFilterDraft(
            conditions: conditions, join: conditionsJoin, isUncategorized: isUncategorized
        )
        if draft != seed { onApply(draft) }
        return true
    }

    func removeUncategorized() {
        isUncategorized = false
    }

    /// The edited conditions, or nil after showing what has to be fixed.
    /// They keep the filter's order, and the new ones follow.
    func validatedConditions() -> [SavedFilterCondition]? {
        do {
            var kept = Dictionary(uniqueKeysWithValues: preservedConditions.map { ($0.id, $0) })
            var added: [SavedFilterCondition] = []
            for draft in drafts {
                guard let condition = try draft.edited(currency: currency) else { continue }
                if draft.source == nil { added.append(condition) } else { kept[condition.id] = condition }
            }
            validationMessage = nil
            return seededConditions.compactMap { kept[$0.id] } + added
        } catch {
            validationMessage = (error as? TransactionFilterDraftError)?.localizedDescription ?? error.userFacingMessage
            return nil
        }
    }

    /// Shows why a write of these conditions was refused, where a validation message goes.
    func showSaveFailure(_ message: String) {
        validationMessage = message
    }

    func resetDraft() {
        drafts = TransactionFilterField.allCases.map(TransactionFilterConditionDraft.init(field:))
        seededConditions.removeAll()
        preservedConditions.removeAll()
        conditionsJoin = .and
        isUncategorized = false
        errorMessage = nil
        validationMessage = nil
    }

    private func performOptionsLoad(
        generation: Int,
        budgetID: String,
        repository: any TransactionRepositoryProtocol,
        categoryRepository: any BudgetCategoryLifecycleRepositoryProtocol,
        availableAccounts: [ActualAccount]?
    ) async {
        defer {
            if loadGeneration.isCurrent(generation, requiringNotCancelled: false) {
                isLoading = false
                optionLoadTask = nil
            }
        }
        do {
            let options = try await repository.editorOptions(
                budgetID: budgetID,
                month: YearMonth(date: Date()).rawValue
            )
            let choices = try await categoryRepository.categoryChoices(budgetID: budgetID)
            guard loadGeneration.isCurrent(generation, requiringNotCancelled: false), !Task.isCancelled else { return }
            var accountByID = Dictionary(uniqueKeysWithValues: options.openAccounts.map { ($0.id, $0) })
            for account in availableAccounts ?? [] { accountByID[account.id] = account }
            accounts = accountByID.values.map { account in
                TransactionFilterOption(id: account.id, title: account.closed ? "\(account.name) (Closed)" : account.name)
            }.sorted(by: optionOrder)
            let payeeNames = TransactionEditorPayeeOptions(accounts: Array(accountByID.values), payees: options.payees)
            payees = options.payees.compactMap { payee in
                guard let id = payee.id else { return nil }
                let title = payeeNames.displayName(for: payee)
                guard !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
                return TransactionFilterOption(id: id, title: title)
            }.sorted(by: optionOrder)
            categories = choices.categories.compactMap { category in
                guard let id = category.id,
                      !category.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
                return TransactionFilterOption(id: id, title: category.name.actualistCategoryNameParts.name)
            }.sorted(by: optionOrder)
            categoryGroups = choices.groups.compactMap { group in
                guard !group.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
                return TransactionFilterOption(id: group.id, title: group.name)
            }.sorted(by: optionOrder)
        } catch {
            guard loadGeneration.isCurrent(generation, requiringNotCancelled: false), !Task.isCancelled, !error.isCancellation else { return }
            errorMessage = error.userFacingMessage
        }
    }

    private func hydrate(_ conditions: [SavedFilterCondition]) {
        seededConditions = conditions
        var filledFields: Set<TransactionFilterField> = []
        for condition in conditions {
            guard let draft = TransactionFilterConditionDraft(condition, currency: currency) else {
                preservedConditions.append(condition)
                continue
            }
            if filledFields.insert(draft.field).inserted,
               let index = drafts.firstIndex(where: { $0.field == draft.field }) {
                drafts[index] = draft
            } else {
                insert(draft)
            }
        }
    }

    private func insert(_ draft: TransactionFilterConditionDraft) {
        let index = drafts.lastIndex { $0.field == draft.field }.map { $0 + 1 } ?? drafts.endIndex
        drafts.insert(draft, at: index)
    }

    private func options(in field: TransactionFilterField) -> [TransactionFilterOption] {
        switch field {
        case .account: accounts
        case .payee: payees
        case .category: categories
        case .categoryGroup: categoryGroups
        case .date, .amount, .notes, .cleared, .reconciled, .transfer: []
        }
    }

    private func optionOrder(_ lhs: TransactionFilterOption, _ rhs: TransactionFilterOption) -> Bool {
        let order = lhs.title.localizedCaseInsensitiveCompare(rhs.title)
        return order == .orderedSame ? lhs.id < rhs.id : order == .orderedAscending
    }

    private func conditionSummary(_ condition: TransactionQueryCondition) -> String {
        let text = switch condition {
        case .date, .period, .range(.date): "Date condition"
        case .amount, .range(.amount): "Amount condition"
        case .account(let value): summary(field: .account, value: value)
        case .payee(let value): summary(field: .payee, value: value)
        case .category(let value): summary(field: .category, value: value)
        case .categoryGroup(let value): summary(field: .categoryGroup, value: value)
        case .name(let name): "\(TransactionFilterField(rawValue: name.field.rawValue)?.title ?? "") name condition"
        case .notes: "Notes condition"
        case .accountOnBudget: "Account condition"
        case .flag(let flag, _): "\(flag.rawValue.capitalized) condition"
        case .transfer(let value), .transferPayee(let value): "\(value ? "Transfer" : "Non-transfer") transactions"
        }
        return "\(text) (not editable here)"
    }

    private func summary(field: TransactionFilterField, value: TransactionQueryIDCondition) -> String {
        let values = value.values.map { id in
            guard let id else { return "No \(field.name)" }
            return id.allSatisfy(\.isWhitespace) ? "nothing" : optionTitle(for: id, in: field)
        }
        guard !values.isEmpty else { return "\(field.title) with no value" }
        return "\(field.title) \(RulePresentation.operationName(value.operation.rawValue).lowercased()) "
            + values.joined(separator: ", ")
    }
}
