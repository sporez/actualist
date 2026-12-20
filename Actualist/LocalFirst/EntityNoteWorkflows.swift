import Foundation

/// Entity notes (category, category group, account and budget-month notes)
/// on the store: the note read and its write. The store owns it.
@MainActor
final class EntityNoteWorkflows {
    // The store creates this lazily and keeps it for its whole life, so the
    // store outlives every holder of it.
    private unowned let store: LocalFirstActualStore

    init(store: LocalFirstActualStore) {
        self.store = store
    }

    func entityNote(
        target: ActualNoteTarget,
        budgetID: String
    ) async throws -> ActualNoteBody {
        let opening = try BudgetSession.require(store.session, for: budgetID)
        let note = try await EntityNoteSQL.fetchEntityNote(target: target, in: opening.database)
        try store.requireSyncSession(database: opening.database, budgetID: budgetID, generation: opening.generation)
        return note
    }

    func setEntityNoteAndRefresh(
        target: ActualNoteTarget,
        userBody: String,
        budgetID: String
    ) async throws {
        let database = try store.requireDatabase(for: budgetID)
        let commit = try await EntityNoteSQL.setEntityNote(
            target: target,
            userBody: userBody,
            in: database
        )
        guard commit.appliedCount > 0 else {
            return
        }

        await store.finishCommittedWrite(database: database, budgetID: budgetID, change: commit.change)
    }
}

extension EntityNoteWorkflows: EntityNotesRepositoryProtocol { }
