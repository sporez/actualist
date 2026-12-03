import Foundation

/// Owns debounced preview identity and cancellation for the template editor.
/// The editor view model remains responsible for deciding whether drafts are
/// previewable and for applying the result to screen state.
@MainActor
final class BudgetTemplateEditorPreviewCoordinator {
    typealias Loader = @MainActor ([BudgetTemplateDraft]) async throws -> BudgetTemplateCategoryDryRun?
    typealias Completion = @MainActor (Result<BudgetTemplateCategoryDryRun?, Error>) -> Void

    /// The debounce wait. Injectable so tests control the delay instead of sleeping.
    typealias Sleep = @Sendable (Duration) async throws -> Void

    private var generation = OperationGeneration()
    private var task: Task<Void, Never>?
    private let sleep: Sleep

    init(sleep: @escaping Sleep = { try await Task.sleep(for: $0) }) {
        self.sleep = sleep
    }

    func schedule(
        drafts: [BudgetTemplateDraft],
        delay: Duration,
        load: @escaping Loader,
        completion: @escaping Completion
    ) {
        let requestGeneration = generation.begin()
        task?.cancel()
        let sleep = self.sleep
        task = Task { [weak self] in
            if delay > .zero {
                do {
                    try await sleep(delay)
                } catch {
                    return
                }
            }
            guard let self,
                  !Task.isCancelled,
                  self.generation.isCurrent(requestGeneration, requiringNotCancelled: false) else {
                return
            }
            do {
                let preview = try await load(drafts)
                guard !Task.isCancelled,
                      self.generation.isCurrent(requestGeneration, requiringNotCancelled: false) else {
                    return
                }
                completion(.success(preview))
            } catch {
                guard !Task.isCancelled,
                      self.generation.isCurrent(requestGeneration, requiringNotCancelled: false) else {
                    return
                }
                completion(.failure(error))
            }
        }
    }

    func cancel() {
        generation.begin()
        task?.cancel()
        task = nil
    }
}
