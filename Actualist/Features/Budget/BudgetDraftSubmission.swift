import Foundation

/// Retained across a suspension or a transfer review, including same-file reopens.
@MainActor
struct BudgetActionOpening {
    private let generation: Int
    private let currentGeneration: @MainActor () -> Int

    init(_ currentGeneration: @escaping @MainActor () -> Int) {
        self.currentGeneration = currentGeneration
        generation = currentGeneration()
    }

    var isCurrent: Bool { generation == currentGeneration() }
}

/// The submit protocol shared by the budget draft workflows (assignment,
/// category template, Move Money): mark the draft as refetching once the write
/// commits, drop a result for a superseded context, and invalidate when the
/// budget mode changed. The caller applies the returned outcome to its own draft.
@MainActor
enum BudgetDraftSubmission {
    enum Outcome {
        /// The workflow context changed while the write ran; leave the draft alone.
        case superseded
        /// The budget changed under the draft; the caller invalidates its workflow.
        case invalidated
        case loaded(LoadedBudgetMonth)
        /// The write committed but its month could not be read back. The draft
        /// is spent (resubmitting would repeat the write); the caller reloads.
        case committedRefreshPending
        case failed(BudgetAssignmentSubmissionState)
    }

    /// What a workflow hands its view model once the write has committed.
    enum Completion {
        case loaded(LoadedBudgetMonth)
        case refreshPending

        init(_ month: LoadedBudgetMonth?) {
            self = month.map(Self.loaded) ?? .refreshPending
        }
    }

    static func run<Context: Equatable>(
        context: Context,
        modeIdentity: BudgetModeIdentity?,
        currentContext: () -> Context?,
        onCommitted: () -> Void = {},
        markRefetching: @escaping @MainActor @Sendable () -> Void,
        write: (@escaping @MainActor @Sendable () async -> Void) async throws -> LoadedBudgetMonth?
    ) async -> Outcome {
        do {
            let loadedMonth = try await write {
                await MainActor.run { markRefetching() }
            }
            onCommitted()
            guard currentContext() == context else { return .superseded }
            guard let loadedMonth else { return .committedRefreshPending }
            guard loadedMonth.modeIdentity == modeIdentity else { return .invalidated }
            return .loaded(loadedMonth)
        } catch {
            guard currentContext() == context else { return .superseded }
            if case BudgetModeWriteError.budgetChanged = error {
                return .invalidated
            }
            return .failed(error.userFacingMessage.map(BudgetAssignmentSubmissionState.failed) ?? .draft)
        }
    }
}
