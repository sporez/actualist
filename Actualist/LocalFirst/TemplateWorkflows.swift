import Foundation
import Observation

@MainActor
@Observable
final class TemplateBrowserCacheState {
    fileprivate(set) var snapshot: BudgetTemplateBrowserSnapshot?
    @ObservationIgnored fileprivate var reads = CacheReadOrder()
}

/// Template authoring on the store: the editor, browser and dry-run reads, the
/// template write with the reload that follows, and the Apply Templates
/// previews. The browser snapshot belongs to the current opening.
@MainActor
final class TemplateWorkflows {
    // The store creates this lazily and keeps it for its whole life, so the
    // store outlives every holder of it.
    private unowned let store: LocalFirstActualStore

    init(store: LocalFirstActualStore) {
        self.store = store
    }

    func setCategoryTemplatesAndRefresh(
        categoryID: String,
        drafts: [BudgetTemplateDraft],
        budgetID: String,
        month: String
    ) async throws -> LoadedBudgetMonth? {
        let opening = try BudgetSession.require(store.session, for: budgetID)
        let database = opening.database
        let goalDefJSON: String?
        if drafts.isEmpty {
            goalDefJSON = nil
        } else {
            goalDefJSON = try BudgetTemplateDefinition.encode(drafts)
        }
        var builder = LocalFirstSyncMessageBuilder()
        let messages = try await TemplateAuthoringSQL.setCategoryTemplateMessages(
            categoryID: categoryID,
            goalDefJSON: goalDefJSON,
            builder: &builder,
            in: database
        )
        let change = try await messages.isEmpty
            ? .none : database.commitLocalSyncMessagesAndEnqueue(messages).change
        return await store.budget.reloadAfterSave(month, in: opening, change: change)
    }

    func dryRunCategoryTemplate(
        categoryID: String,
        drafts: [BudgetTemplateDraft],
        budgetID: String,
        month: String
    ) async throws -> BudgetTemplateCategoryDryRun {
        let opening = try BudgetSession.require(store.session, for: budgetID)
        let goalDefJSON: String?
        if drafts.isEmpty {
            goalDefJSON = nil
        } else {
            goalDefJSON = try BudgetTemplateDefinition.encode(drafts)
        }
        let result = try await TemplatePreviewSQL.dryRunCategoryTemplate(
            categoryID: categoryID,
            goalDefJSON: goalDefJSON,
            month: month,
            in: opening.database
        )
        try store.requireSyncSession(database: opening.database, budgetID: budgetID, generation: opening.generation)
        return result
    }

    func categoryTemplateEditorSnapshot(
        categoryID: String,
        budgetID: String
    ) async throws -> BudgetTemplateEditorSnapshot {
        let opening = try BudgetSession.require(store.session, for: budgetID)
        let snapshot = try await TemplateAuthoringSQL.categoryTemplateEditorSnapshot(categoryID: categoryID, in: opening.database)
        try store.requireSyncSession(database: opening.database, budgetID: budgetID, generation: opening.generation)
        return snapshot
    }

    func categoryTemplateBrowserSnapshot(
        budgetID: String
    ) async throws -> BudgetTemplateBrowserSnapshot {
        let opening = try BudgetSession.require(store.session, for: budgetID)
        let cache = opening.templateBrowser
        // Selection can change during the read without invalidating the template cache.
        var month: String? { opening.budgetMonth.loaded?.selectedMonth }
        if var cached = cache.snapshot {
            if let month {
                cached.month = month
            }
            return cached
        }
        let database = opening.database
        let ticket = cache.reads.begin()
        let revision = store.cachePublicationRevision
        var snapshot = try await TemplateAuthoringSQL.categoryTemplateBrowserSnapshot(in: database)
        #if DEBUG
        await store.testSeams?.readPublicationHook?(.templateBrowser)
        #endif
        try store.requireSyncSession(database: database, budgetID: budgetID, generation: opening.generation)
        if revision == store.cachePublicationRevision, cache.reads.accept(ticket) {
            cache.snapshot = snapshot
        }
        if let month {
            snapshot.month = month
        }
        return snapshot
    }

    func previewBudgetTemplate(
        command: BudgetTemplateCommand,
        budgetID: String,
        month: String
    ) async throws -> BudgetTemplateApplyPreview {
        let opening = try BudgetSession.require(store.session, for: budgetID)
        var preview = try await TemplatePreviewSQL.previewBudgetTemplate(
            command: command,
            month: month,
            in: opening.database
        )
        try store.requireSyncSession(database: opening.database, budgetID: budgetID, generation: opening.generation)
        preview.reviewRevision?.sessionGeneration = opening.generation
        return preview
    }

    func previewBudgetTemplatePair(
        budgetID: String,
        month: String,
        excluding: Set<String>
    ) async throws -> BudgetTemplateApplyPreviewPair {
        let opening = try BudgetSession.require(store.session, for: budgetID)
        var pair = try await TemplatePreviewSQL.previewBudgetTemplatePair(
            month: month, excluding: excluding, in: opening.database
        )
        try store.requireSyncSession(database: opening.database, budgetID: budgetID, generation: opening.generation)
        pair.fillEmpty.bind(to: opening.generation)
        pair.overwrite.bind(to: opening.generation)
        return pair
    }
}

extension TemplateWorkflows: BudgetTemplateRepositoryProtocol { }

extension TemplateWorkflows: BudgetCacheOwner {
    func invalidateCaches(_ caches: Set<BudgetCache>, in opening: BudgetSession) {
        opening.templateBrowser.snapshot = nil
    }

    /// The browser is read again when it next opens.
    func refreshCaches(
        _ caches: Set<BudgetCache>,
        after change: BudgetDataChange,
        database: BudgetDatabase,
        budgetID: String
    ) async throws {
        let opening = try BudgetSession.require(store.session, for: budgetID)
        try store.requireSyncSession(database: database, budgetID: budgetID, generation: opening.generation)
        invalidateCaches(caches, in: opening)
    }
}
