import Foundation

/// Exact local-budget identity captured while a template preview reads SQLite.
/// The CRDT count catches older remote inserts that a max timestamp cannot see.
struct BudgetTemplateReviewRevision: Equatable, Sendable {
    private struct SQLiteRevision: Equatable, Sendable {
        let month: String
        let modeIdentity: BudgetModeIdentity
        let messageCount: Int
        let maxMessageTimestamp: String?
    }

    private let revision: SQLiteRevision
    var sessionGeneration: Int?

    var month: String { revision.month }
    var modeIdentity: BudgetModeIdentity { revision.modeIdentity }
    var messageCount: Int { revision.messageCount }
    var maxMessageTimestamp: String? { revision.maxMessageTimestamp }

    init(month: String, modeIdentity: BudgetModeIdentity, messageCount: Int, maxMessageTimestamp: String?) {
        revision = SQLiteRevision(
            month: month,
            modeIdentity: modeIdentity,
            messageCount: messageCount,
            maxMessageTimestamp: maxMessageTimestamp
        )
    }

    // Equality identifies persisted content. Write admission checks the opening separately.
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.revision == rhs.revision
    }
}

/// Editor / category dry-run: demand with skip-available-clamp.
struct BudgetTemplateCategoryDryRun: Equatable, Sendable {
    var budgeted: Int
    var perTemplate: [Int]
}

struct BudgetTemplateCategoryMetric: Equatable, Sendable {
    enum Kind: String, Equatable, Sendable {
        case available
        case balance
        case received

        var title: String {
            switch self {
            case .available: "Available"
            case .balance: "Balance"
            case .received: "Received"
            }
        }
    }

    var kind: Kind
    var before: Int
    var after: Int

    var title: String { kind.title }
}

/// Apply confirmation preview: clamped like the write path. No budget writes.
struct BudgetTemplateApplyPreview: Equatable, Sendable {
    var modeIdentity: BudgetModeIdentity? = nil
    var assigned: Int
    var leftover: Int
    var isTrackingBudget: Bool
    var currency: BudgetCurrency
    var categories: [Category]
    /// Positive assignment deltas released by this exact apply.
    var released: Int = 0
    /// The demand captured immediately before the apply clamp in the engine.
    var evaluatedDemand: Int = 0
    /// Net new target amount after existing assignments in this apply's
    /// scope are reused. This intentionally does not subtract To Budget.
    var fundingRequired: Int = 0
    /// Positive demand lost at the engine's actual available-funds clamp.
    var stillNeeded: Int = 0
    /// Envelope uses these as To Budget; tracking uses them as Total Saved.
    var availableBefore: Int = 0
    var availableAfter: Int = 0
    /// True when the apply has goal metadata work even though it may move no money.
    var hasNonMoneyUpdates: Bool = false
    /// Whether the selected command found a template it can evaluate, even
    /// when no assignment would change.
    var hasEligibleTemplates: Bool = false
    /// The exact SQLite revision used to calculate this preview.
    var reviewRevision: BudgetTemplateReviewRevision? = nil
    /// Month review only. Categories the review skipped, with the content the
    /// full run showed for them. `categories` and the totals leave them out.
    var skipped: [Category] = []
    /// Month review only. Categories whose template can't be applied. They are
    /// left out of the run instead of failing the whole review.
    var blocked: [BlockedCategory] = []
    /// Month review only. Every category this preview left out (skipped and
    /// blocked); the reviewed apply must exclude exactly these.
    var excludedCategoryIDs: Set<String> = []
    /// Month review only. The tiles the full run shows, in its order. Only
    /// these can be skipped. Empty for a single-category preview.
    var baselineTileIDs: [String] = []

    struct BlockedCategory: Equatable, Sendable {
        enum Reason: Equatable, Sendable {
            case staleNote
            case unsupported
            /// A problem the person can fix, as a sentence with no names in it.
            case refused(String)
        }

        var categoryID: String
        var name: String
        var reason: Reason
    }

    struct Category: Equatable, Sendable {
        var categoryID: String
        var name: String
        var current: Int
        var proposed: Int
        var perTemplate: [Int]
        var drafts: [BudgetTemplateDraft]
        /// Priority levels from the eligible apply entries, including entries
        /// that the editor draft representation cannot retain exactly.
        var priorityLevels: [Int] = []
        /// Demand captured by the same engine pass as `proposed`.
        var evaluatedDemand: Int = 0
        /// Positive evaluated demand not met by `proposed`.
        var shortfall: Int = 0
        /// Assignment metadata for a goal-only write or orphan-goal cleanup.
        var isGoalOnlyUpdate: Bool = false
        var goalBefore: Int? = nil
        var goalAfter: Int? = nil
        /// Follows BudgetModePresentation: Available for envelope, Balance
        /// for tracking expenses, and Received for tracking income.
        var metric: BudgetTemplateCategoryMetric

    }
}

/// One mode's result in a paired preview. Validation is isolated per mode so
/// an unsupported Fill Empty definition does not discard a valid Overwrite.
enum BudgetTemplatePreviewOutcome: Equatable, Sendable {
    case ready(BudgetTemplateApplyPreview)
    case failed(String)

    mutating func bind(to generation: Int) {
        guard case .ready(var preview) = self else { return }
        preview.reviewRevision?.sessionGeneration = generation
        self = .ready(preview)
    }
}

/// Fill Empty and Overwrite calculated from one `BudgetDatabase.queue.read`
/// snapshot. The two outcomes are intentionally independent.
struct BudgetTemplateApplyPreviewPair: Equatable, Sendable {
    var fillEmpty: BudgetTemplatePreviewOutcome
    var overwrite: BudgetTemplatePreviewOutcome
}
