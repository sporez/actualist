import Foundation
import Observation

struct TransactionRulePreviewRequest: Equatable, Sendable {
    let budgetID: String
    let draft: TransactionDraft
    let categorySelection: TransactionEditorCategoryState
}

enum TransactionRulePreviewOutcome: Equatable, Sendable {
    case applied(TransactionRulePreview)
    case stale
    case unsupported
    case failed(String)
}

@MainActor
@Observable
final class TransactionRulePreviewCoordinator {
    private(set) var isRunning = false
    private(set) var skippedUnsupportedRule = false
    @ObservationIgnored private var generation = OperationGeneration()

    func preview(
        request: TransactionRulePreviewRequest,
        repository: any TransactionRepositoryProtocol,
        currentRequest: @escaping @MainActor @Sendable () -> TransactionRulePreviewRequest?
    ) async -> TransactionRulePreviewOutcome {
        let requestGeneration = generation.begin()
        isRunning = true
        skippedUnsupportedRule = false
        defer {
            if generation.isCurrent(requestGeneration, requiringNotCancelled: false) {
                isRunning = false
            }
        }

        do {
            let preview = try await repository.previewRules(
                for: request.draft,
                budgetID: request.budgetID
            )
            guard !Task.isCancelled,
                  generation.isCurrent(requestGeneration, requiringNotCancelled: false),
                  currentRequest() == request else {
                return .stale
            }
            skippedUnsupportedRule = preview.skippedUnsupportedRule
            return .applied(preview)
        } catch {
            guard let reason = error.userFacingMessage, !Task.isCancelled,
                  generation.isCurrent(requestGeneration, requiringNotCancelled: false),
                  currentRequest() == request else {
                return .stale
            }
            if let localFirstError = error as? LocalFirstError,
               localFirstError == .unsupportedWrite {
                return .unsupported
            }
            return .failed("Could not apply your payee rules. \(reason)")
        }
    }

    func cancel() {
        generation.begin()
        isRunning = false
        skippedUnsupportedRule = false
    }
}
