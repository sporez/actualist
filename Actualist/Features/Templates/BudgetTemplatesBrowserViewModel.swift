import Foundation
import Observation

struct BudgetTemplatesBrowserSection: Equatable, Identifiable, Sendable {
    enum Kind: Equatable, Sendable {
        case group(String)
        case hidden
    }

    var kind: Kind
    var title: String
    var rows: [BudgetTemplatesBrowserRow]

    var id: String {
        switch kind {
        case .group(let groupID):
            "group-\(groupID)"
        case .hidden:
            "hidden"
        }
    }
}

struct BudgetTemplatesBrowserRow: Equatable, Identifiable, Sendable {
    var id: String
    var title: String
    var subtitle: String
}

@MainActor
@Observable
final class BudgetTemplatesBrowserViewModel {
    private(set) var snapshot = BudgetTemplateBrowserSnapshot.empty
    private enum LoadState {
        case unread, loading, finished
    }

    private var loadState: LoadState = .unread
    var isLoading: Bool { loadState != .finished && snapshot.categories.isEmpty }

    var errorMessage: String?
    var isPrivacyModeEnabled = false
    var isHiddenSectionExpanded = false

    @ObservationIgnored private var loadGeneration = OperationGeneration()
    @ObservationIgnored private var changes = BudgetChangeCursor()
    private var opening: (budgetID: String, generation: Int)?
    private var hasBudget: Bool { opening != nil }

    // The browser combines category definitions with the selected budget month.
    private static let followedCaches: Set<BudgetCache> = [.templateBrowser, .budgetMonth]

    struct LoadContext: Equatable {
        let budgetID: String?
        var generation = 0
        var revision: UInt64?
    }

    static func loadContext(using appState: AppState) -> LoadContext {
        .init(
            budgetID: appState.settings.selectedBudgetID,
            generation: appState.localFirstStore.budgetSessionGeneration,
            revision: appState.dataRevision(of: followedCaches)
        )
    }

    var hasTemplates: Bool {
        snapshot.categories.contains(where: \.hasDefinition)
    }

    var canAdd: Bool {
        hasBudget && !isLoading
    }

    var visibleSections: [BudgetTemplatesBrowserSection] {
        sections(
            from: snapshot.categories.filter { $0.hasDefinition && !$0.isEffectivelyHidden }
        )
    }

    var hiddenSection: BudgetTemplatesBrowserSection? {
        let rows = snapshot.categories
            .filter { $0.hasDefinition && $0.isEffectivelyHidden }
            .map(makeRow)
        guard !rows.isEmpty else {
            return nil
        }
        return BudgetTemplatesBrowserSection(kind: .hidden, title: "Hidden", rows: rows)
    }

    var pickerVisibleSections: [BudgetTemplatesBrowserSection] {
        sections(
            from: snapshot.categories.filter { !$0.hasDefinition && !$0.isEffectivelyHidden }
        )
    }

    var pickerHiddenSection: BudgetTemplatesBrowserSection? {
        let rows = snapshot.categories
            .filter { !$0.hasDefinition && $0.isEffectivelyHidden }
            .map(makeRow)
        guard !rows.isEmpty else {
            return nil
        }
        return BudgetTemplatesBrowserSection(kind: .hidden, title: "Hidden", rows: rows)
    }

    var pickerIsEmpty: Bool {
        pickerVisibleSections.isEmpty && pickerHiddenSection == nil
    }

    var emptyTitle: String {
        hasBudget ? "No Templates" : "No Budget"
    }

    var emptyDescription: String {
        hasBudget
            ? "Add a template to a category. Categories with templates appear here."
            : "Open a budget to manage templates."
    }

    func load(
        repository: any BudgetTemplateRepositoryProtocol,
        context: LoadContext,
        force: Bool = false
    ) async {
        guard !Task.isCancelled else { return }
        if opening?.budgetID != context.budgetID || opening?.generation != context.generation {
            snapshot = .empty
            isHiddenSectionExpanded = false
            errorMessage = nil
            changes = BudgetChangeCursor()
        } else if !force, loadState == .finished, !changes.isStale(context.revision) {
            return
        }
        let requestGeneration = loadGeneration.begin()
        guard let budgetID = context.budgetID, !budgetID.isEmpty else {
            opening = nil
            loadState = .finished
            return
        }

        opening = (budgetID, context.generation)
        loadState = .loading
        do {
            let loaded = try await repository.categoryTemplateBrowserSnapshot(budgetID: budgetID)
            guard loadGeneration.isCurrent(requestGeneration, requiringNotCancelled: true) else {
                return
            }
            changes.readStarting(latest: context.revision ?? 0)
            snapshot = loaded
            errorMessage = nil
        } catch {
            guard loadGeneration.isCurrent(requestGeneration, requiringNotCancelled: true) else {
                return
            }
            guard let message = error.userFacingMessage else {
                loadState = .unread
                return
            }
            errorMessage = message
        }
        loadState = .finished
    }

    func toggleHiddenSection() {
        isHiddenSectionExpanded.toggle()
    }

    func editorTarget(for categoryID: String) -> BudgetTemplateEditorTarget? {
        guard let category = snapshot.categories.first(where: { $0.id == categoryID }) else {
            return nil
        }
        return BudgetTemplateEditorTarget(
            categoryID: category.id,
            categoryName: category.name.actualistCategoryNameParts.name,
            month: snapshot.month
        )
    }

    private func sections(
        from categories: [BudgetTemplateBrowserCategory]
    ) -> [BudgetTemplatesBrowserSection] {
        var sections: [BudgetTemplatesBrowserSection] = []
        var indexByGroup: [String: Int] = [:]
        for category in categories {
            let row = makeRow(category)
            if let index = indexByGroup[category.groupID] {
                sections[index].rows.append(row)
                continue
            }
            indexByGroup[category.groupID] = sections.count
            sections.append(
                BudgetTemplatesBrowserSection(
                    kind: .group(category.groupID),
                    title: category.groupName,
                    rows: [row]
                )
            )
        }
        return sections
    }

    private func makeRow(_ category: BudgetTemplateBrowserCategory) -> BudgetTemplatesBrowserRow {
        BudgetTemplatesBrowserRow(
            id: category.id,
            title: category.name.actualistCategoryNameParts.name,
            subtitle: BudgetTemplateSummary.line(
                drafts: category.drafts,
                currency: snapshot.currency,
                randomized: isPrivacyModeEnabled,
                seed: category.id
            )
        )
    }
}
