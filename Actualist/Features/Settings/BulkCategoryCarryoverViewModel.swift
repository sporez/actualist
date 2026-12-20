import Foundation
import Observation

struct BulkCategoryCarryoverStatus: Equatable, Sendable {
    let modeIdentity: BudgetModeIdentity?
    let month: String
    let categoryCount: Int
    let enabledCount: Int

    init(loadedMonth: LoadedBudgetMonth) {
        modeIdentity = loadedMonth.modeIdentity
        let categories = loadedMonth.month.categoryGroups
            .flatMap(\.categories)
            .filter { !$0.isIncome }
        month = loadedMonth.selectedMonth
        categoryCount = categories.count
        enabledCount = categories.reduce(0) { $0 + ($1.carryover ? 1 : 0) }
    }

    var allEnabled: Bool {
        categoryCount > 0 && enabledCount == categoryCount
    }

    var canEnableAll: Bool {
        enabledCount < categoryCount
    }

    var canDisableAll: Bool {
        enabledCount > 0
    }

    var detail: String {
        guard categoryCount > 0 else {
            return "No expense categories"
        }
        if allEnabled {
            return "On for all \(categoryCount) categories"
        }
        if enabledCount == 0 {
            return "Off for all \(categoryCount) categories"
        }
        return "On for \(enabledCount) of \(categoryCount) categories"
    }

    var monthTitle: String { ActualDateDisplay.monthYear(month, width: .wide) ?? month }
}

@MainActor
@Observable
final class BulkCategoryCarryoverViewModel {
    enum State: Equatable {
        case idle
        case loading(previous: BulkCategoryCarryoverStatus?)
        case ready(BulkCategoryCarryoverStatus)
        case applying(BulkCategoryCarryoverStatus, carryover: Bool)
        case failed(previous: BulkCategoryCarryoverStatus?, message: String)

        var status: BulkCategoryCarryoverStatus? {
            switch self {
            case .idle: nil
            case let .loading(previous), let .failed(previous, _):
                previous
            case let .ready(status), let .applying(status, _):
                status
            }
        }
    }

    private(set) var state: State = .loading(previous: nil)
    @ObservationIgnored private var generation = OperationGeneration()

    var status: BulkCategoryCarryoverStatus? { state.status }

    var isLoading: Bool {
        if case .loading = state { return true }
        return false
    }

    var isApplying: Bool {
        if case .applying = state { return true }
        return false
    }

    var errorMessage: String? {
        if case let .failed(_, message) = state { return message }
        return nil
    }

    func reset() {
        generation.begin()
        state = .loading(previous: nil)
    }

    func load(
        budgetID: String,
        preferredMonth: String,
        repository: any BudgetRepositoryProtocol
    ) async {
        let requestGeneration = generation.begin()
        state = .loading(previous: state.status)

        do {
            let loaded = try await repository.currentBudgetMonth(
                budgetID: budgetID,
                preferredMonth: preferredMonth
            )
            guard generation.isCurrent(requestGeneration, requiringNotCancelled: false) else { return }
            state = .ready(BulkCategoryCarryoverStatus(loadedMonth: loaded))
        } catch {
            guard generation.isCurrent(requestGeneration, requiringNotCancelled: false) else { return }
            state = error.userFacingMessage.map { .failed(previous: state.status, message: $0) }
                ?? state.status.map(State.ready) ?? .idle
        }
    }

    func setAll(
        carryover: Bool,
        budgetID: String,
        opening: BudgetActionOpening,
        repository: any BudgetRepositoryProtocol
    ) async {
        guard let currentStatus = state.status,
              !isApplying,
              carryover ? currentStatus.canEnableAll : currentStatus.canDisableAll else {
            return
        }

        let requestGeneration = generation.begin()
        state = .applying(currentStatus, carryover: carryover)

        do {
            let loaded = try await repository.setAllExpenseCategoryCarryoverAndRefresh(expectedMode: currentStatus.modeIdentity,
                carryover: carryover,
                budgetID: budgetID,
                startMonth: currentStatus.month
            )
            guard generation.isCurrent(requestGeneration, requiringNotCancelled: false) else { return }
            guard let loaded else {
                guard opening.isCurrent else {
                    state = .idle
                    return
                }
                state = .ready(currentStatus)
                await load(budgetID: budgetID, preferredMonth: currentStatus.month, repository: repository)
                return
            }
            guard loaded.modeIdentity == currentStatus.modeIdentity else {
                state = .failed(
                    previous: currentStatus,
                    message: BudgetModeWriteError.budgetChanged.localizedDescription
                )
                return
            }
            state = .ready(BulkCategoryCarryoverStatus(loadedMonth: loaded))
        } catch {
            guard generation.isCurrent(requestGeneration, requiringNotCancelled: false) else { return }
            state = error.userFacingMessage.map { .failed(previous: currentStatus, message: $0) } ?? .ready(currentStatus)
        }
    }
}
