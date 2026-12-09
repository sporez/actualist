import Foundation
import Observation

@MainActor
@Observable
final class EntityNotesViewModel {
    enum Phase: Equatable {
        case idle
        case loading
        case editing(errorMessage: String?)
        case saving
        case privacy
    }

    let target: ActualNoteTarget
    let budgetID: String
    let isPrivacyModeEnabled: Bool
    var text = "" {
        didSet { hasEdited = hasEdited || text != oldValue }
    }
    private(set) var phase: Phase
    @ObservationIgnored private var hasEdited = false

    @ObservationIgnored private var generation = OperationGeneration()

    init(
        target: ActualNoteTarget,
        budgetID: String,
        isPrivacyModeEnabled: Bool
    ) {
        self.target = target
        self.budgetID = budgetID
        self.isPrivacyModeEnabled = isPrivacyModeEnabled
        phase = isPrivacyModeEnabled ? .privacy : .idle
    }

    var isLoading: Bool { phase == .loading }
    var isSaving: Bool { phase == .saving }

    var canSave: Bool {
        if case .editing = phase {
            return true
        }
        return false
    }

    var errorMessage: String? {
        if case .editing(let errorMessage) = phase {
            return errorMessage
        }
        return nil
    }

    func load(repository: any EntityNotesRepositoryProtocol) async {
        guard !isPrivacyModeEnabled, phase == .idle else {
            return
        }
        let requestGeneration = generation.begin()
        phase = .loading
        do {
            let body = try await repository.entityNote(target: target, budgetID: budgetID)
            guard generation.isCurrent(requestGeneration, requiringNotCancelled: false) else {
                return
            }
            text = body.userBody
            hasEdited = false
            phase = .editing(errorMessage: nil)
        } catch {
            guard generation.isCurrent(requestGeneration, requiringNotCancelled: false) else {
                return
            }
            phase = error.isCancellation ? .idle : .editing(errorMessage: error.userFacingMessage)
        }
    }

    func save(repository: any EntityNotesRepositoryProtocol) async -> Bool {
        guard !isPrivacyModeEnabled, canSave else {
            return false
        }
        // Actual's notes modal sends nothing for an untouched note. Saving the empty
        // editor of an entity without a note must not create one.
        guard hasEdited else {
            return true
        }
        let requestGeneration = generation.begin()
        phase = .saving
        do {
            try await repository.setEntityNoteAndRefresh(
                target: target,
                userBody: text,
                budgetID: budgetID
            )
            // The note is committed even if the sheet was cancelled meanwhile.
            guard generation.isCurrent(requestGeneration, requiringNotCancelled: false) else {
                return true
            }
            phase = .editing(errorMessage: nil)
            return true
        } catch {
            guard generation.isCurrent(requestGeneration, requiringNotCancelled: false) else {
                return false
            }
            phase = .editing(errorMessage: error.userFacingMessage)
            return false
        }
    }

    func cancel() {
        generation.begin()
        text = ""
        hasEdited = false
        phase = isPrivacyModeEnabled ? .privacy : .idle
    }
}
