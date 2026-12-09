import Foundation
import GRDB

struct BudgetTemplatePreparedPlan: Sendable {
    var compute: BudgetTemplateComputePlan
    var currentBudgeted: [String: Int]
    var currentGoals: [String: Int]
    var entriesByCategory: [String: [BudgetTemplateEntry]]
    var categoryIsIncome: [String: Bool]
    var isTracking: Bool
    var canWriteGoals: Bool
    var orphanGoalCategoryIDs: [String]
    var table: BudgetTable
    var columns: Set<String>
    var initialAvailableBudget: Int
    /// Filled only when the plan collects blocked categories instead of
    /// refusing them; they are left out of `compute`.
    var blocked: [(categoryID: String, reason: BudgetTemplateApplyPreview.BlockedCategory.Reason)] = []
}

/// Template review identity and its protected write precondition live here so
/// the general sync writer only has to invoke one focused validator.

enum TemplatePreviewSQL {
    static func dryRunCategoryTemplate(
        categoryID: String,
        goalDefJSON: String?,
        month: String,
        currentMonth: String? = nil,
        today: String = ActualDateOnly.today(),
        in database: isolated BudgetDatabase
    ) throws -> BudgetTemplateCategoryDryRun {
        let trimmed = categoryID.trimmingCharacters(in: .whitespacesAndNewlines)
        let entries: [BudgetTemplateEntry]
        switch BudgetTemplateDefinition.parseEntries(from: goalDefJSON) {
        case .failure:
            throw LocalFirstError.unsupportedTemplate(
                BudgetTemplateCategoryLock.Reason.unsupportedType.testerFacingReason
            )
        case .success(let parsed):
            entries = parsed
        }
        let templateCount = entries.count
        if trimmed.isEmpty {
            return BudgetTemplateCategoryDryRun(
                budgeted: 0,
                perTemplate: Array(repeating: 0, count: templateCount)
            )
        }
        let zeros = BudgetTemplateCategoryDryRun(
            budgeted: 0,
            perTemplate: Array(repeating: 0, count: templateCount)
        )
        guard let json = goalDefJSON?.trimmingCharacters(in: .whitespacesAndNewlines),
              !json.isEmpty, json != "null", json != "[]" else {
            return zeros
        }

        return try database.queue.read { db in
            let liveIDs = try TemplateCategorySQL.templateCategoryIDsInCategoryOrder(in: database, db: db)
            guard liveIDs.contains(trimmed) else {
                return zeros
            }
            let prepared = try budgetTemplatePlan(
                command: .category(trimmed),
                month: month,
                currentMonth: currentMonth,
                today: today,
                skipAvailableClamp: true,
                goalDefOverrides: [trimmed: json],
                skipStaleCheck: true,
                in: database,
                db: db
            )
            let write = prepared.compute.writes.first { $0.categoryID == trimmed }
            // The plan skips expired targets; each share goes back to its own row.
            let monthValue = try BudgetDatabase.actualMonthValue(month)
            let activeIndices = entries.indices.filter {
                !BudgetTemplateEngine.isExpiredTarget(entries[$0], before: monthValue)
            }
            var perTemplate = Array(repeating: 0, count: templateCount)
            if let contributions = prepared.compute.contributions[trimmed],
               contributions.count == activeIndices.count {
                for (index, share) in zip(activeIndices, contributions) {
                    perTemplate[index] = share
                }
            }
            return BudgetTemplateCategoryDryRun(
                budgeted: write?.amount ?? 0,
                perTemplate: perTemplate
            )
        }
    }

    static func previewBudgetTemplate(
        command: BudgetTemplateCommand,
        month: String,
        currentMonth: String? = nil,
        now: Date = Date(),
        in database: isolated BudgetDatabase
    ) throws -> BudgetTemplateApplyPreview {
        try database.queue.read { db in
            try makeBudgetTemplateApplyPreview(
                command: command,
                month: month,
                currentMonth: currentMonth,
                now: now,
                in: database,
                db: db
            )
        }
    }

    /// Calculates both month-wide Apply modes while holding one SQLite read
    /// snapshot. Each scenario catches its own template validation failure.
    /// `excluding` holds the categories the review skipped.
    static func previewBudgetTemplatePair(
        month: String,
        excluding requested: Set<String> = [],
        currentMonth: String? = nil,
        now: Date = Date(),
        in database: isolated BudgetDatabase
    ) throws -> BudgetTemplateApplyPreviewPair {
        try database.queue.read { db in
            // Both modes read the same snapshot, so they share one history.
            let history = TemplateHistory()
            let fillEmpty = previewBudgetTemplateReviewOutcome(
                command: .fillEmpty,
                excluding: requested,
                month: month,
                currentMonth: currentMonth,
                now: now,
                history: history,
                in: database,
                db: db
            )
            let overwrite = previewBudgetTemplateReviewOutcome(
                command: .overwrite,
                excluding: requested,
                month: month,
                currentMonth: currentMonth,
                now: now,
                history: history,
                in: database,
                db: db
            )
            return BudgetTemplateApplyPreviewPair(fillEmpty: fillEmpty, overwrite: overwrite)
        }
    }

    /// One month mode on the review. The full run decides the tiles. A skip
    /// counts only for a tile this mode shows, so a skip kept from the other
    /// mode can't quietly change this mode's result. A category whose template
    /// can't be applied is left out instead of failing the review.
    private static func previewBudgetTemplateReviewOutcome(
        command: BudgetTemplateCommand,
        excluding requested: Set<String>,
        month: String,
        currentMonth: String?,
        now: Date,
        history: TemplateHistory,
        in database: isolated BudgetDatabase,
        db: Database
    ) -> BudgetTemplatePreviewOutcome {
        do {
            var baseline = try makeBudgetTemplateApplyPreview(
                command: command,
                month: month,
                currentMonth: currentMonth,
                now: now,
                history: history,
                collectBlocked: true,
                in: database,
                db: db
            )
            let tileIDs = baseline.categories.map(\.categoryID)
            baseline.baselineTileIDs = tileIDs
            let skippedIDs = requested.intersection(tileIDs)
            let excludedIDs = skippedIDs.union(baseline.excludedCategoryIDs)
            // Anything left out, blocked included, is priced with the same
            // excluding command the reviewed apply will run.
            guard !excludedIDs.isEmpty else { return .ready(baseline) }
            var selected = try makeBudgetTemplateApplyPreview(
                command: command.excluding(excludedIDs),
                month: month,
                currentMonth: currentMonth,
                now: now,
                history: history,
                collectBlocked: true,
                listed: Set(tileIDs).subtracting(skippedIDs),
                in: database,
                db: db
            )
            selected.blocked = baseline.blocked
            selected.skipped = baseline.categories.filter { skippedIDs.contains($0.categoryID) }
            selected.excludedCategoryIDs = excludedIDs
            selected.baselineTileIDs = tileIDs
            return .ready(selected)
        } catch {
            return .failed(error.userFacingMessage ?? "The template preview could not be loaded.")
        }
    }

    private static func makeBudgetTemplateApplyPreview(
        command: BudgetTemplateCommand,
        month: String,
        currentMonth: String?,
        now: Date,
        history: TemplateHistory = TemplateHistory(),
        collectBlocked: Bool = false,
        listed: Set<String> = [],
        in database: isolated BudgetDatabase,
        db: Database
    ) throws -> BudgetTemplateApplyPreview {
        let prepared = try budgetTemplatePlan(
            command: command,
            month: month,
            currentMonth: currentMonth,
            today: ActualDateOnly.today(now: now),
            skipAvailableClamp: false,
            goalDefOverrides: [:],
            skipStaleCheck: false,
            history: history,
            collectBlocked: collectBlocked,
            in: database,
            db: db
        )
        let names = try TemplateCategorySQL.templateCategoryNames(in: database, db: db)
        let currentValues = try BudgetCategoryValueSQL.categoryValues(through: month, history: history, in: database, db: db)
        let reviewRevision = try budgetTemplateReviewRevision(month: month, in: database, db: db)
        let currency = try BudgetCurrencySQL.budgetCurrency(in: database, db: db)
        let includedTrackingCategoryIDs: Set<String>
        if prepared.isTracking {
            let groups = try BudgetMonthSQL.fetchCategoryGroups(categoryValues: currentValues, in: database, db: db)
            let firstIncomeGroupID = groups.first(where: \.isIncome)?.id
            includedTrackingCategoryIDs = Set(groups
                .filter { $0.isIncome ? $0.id == firstIncomeGroupID : $0.hidden != true }
                .flatMap { $0.categories.filter { $0.hidden != true }.map(\.id) })
        } else {
            includedTrackingCategoryIDs = []
        }
        let writesByCategory = Dictionary(
            uniqueKeysWithValues: prepared.compute.writes.map { ($0.categoryID, $0) }
        )
        var orderedIDs = prepared.compute.writes.map(\.categoryID)
        for categoryID in prepared.orphanGoalCategoryIDs where !orderedIDs.contains(categoryID) {
            orderedIDs.append(categoryID)
        }

        var categories: [BudgetTemplateApplyPreview.Category] = []
        var assigned = 0
        var released = 0
        var hasNonMoneyUpdates = false

        for categoryID in orderedIDs {
            let write = writesByCategory[categoryID]
            let current = prepared.currentBudgeted[categoryID] ?? 0
            let proposed = write?.amount ?? current
            let evaluatedDemand = prepared.compute.evaluatedDemandByCategory[categoryID] ?? 0
            let shortfall = prepared.compute.clampShortfallByCategory[categoryID] ?? 0
            let goalBefore = prepared.currentGoals[categoryID]
            let goalAfter = write?.goal
            let goalChanged = goalBefore != goalAfter
            let entries = prepared.entriesByCategory[categoryID] ?? []
            let isGoalOnly = entries.isGoalOnly
            let isOrphanGoal = prepared.orphanGoalCategoryIDs.contains(categoryID)
            let isGoalOnlyUpdate = isGoalOnly && goalChanged || isOrphanGoal
            guard current != proposed || shortfall > 0 || goalChanged || listed.contains(categoryID) else {
                continue
            }

            let delta = try BudgetTemplateEngine.checkedSubtract(proposed, current)
            if delta >= 0 {
                assigned = try BudgetTemplateEngine.checkedAdd(assigned, delta)
            } else {
                released = try BudgetTemplateEngine.checkedAdd(
                    released,
                    try BudgetTemplateEngine.checkedSubtract(0, delta)
                )
            }
            hasNonMoneyUpdates = hasNonMoneyUpdates || goalChanged

            let beforeValue = currentValues[categoryID] ?? BudgetCategoryValue()
            let afterBalance = try BudgetFinancialCalculation.sum(
                [beforeValue.balance, delta],
                table: prepared.table
            )
            let metric: BudgetTemplateCategoryMetric
            if prepared.isTracking {
                if prepared.categoryIsIncome[categoryID] == true {
                    metric = BudgetTemplateCategoryMetric(
                        kind: .received,
                        before: beforeValue.spent,
                        after: beforeValue.spent
                    )
                } else {
                    metric = BudgetTemplateCategoryMetric(
                        kind: .balance,
                        before: beforeValue.balance,
                        after: afterBalance
                    )
                }
            } else {
                metric = BudgetTemplateCategoryMetric(
                    kind: .available,
                    before: beforeValue.balance,
                    after: afterBalance
                )
            }
            categories.append(BudgetTemplateApplyPreview.Category(
                categoryID: categoryID,
                name: names[categoryID] ?? categoryID,
                current: current,
                proposed: proposed,
                perTemplate: prepared.compute.contributions[categoryID]
                    ?? Array(repeating: 0, count: entries.count),
                drafts: BudgetTemplateDefinition.drafts(
                    from: entries,
                    now: now
                ) ?? [],
                priorityLevels: entries.compactMap { entry in
                    BudgetTemplateEngine.participatesInPriority(entry) ? entry.priority : nil
                },
                evaluatedDemand: evaluatedDemand,
                shortfall: shortfall,
                isGoalOnlyUpdate: isGoalOnlyUpdate,
                goalBefore: goalBefore,
                goalAfter: goalAfter,
                metric: metric
            ))
        }

        let evaluatedDemand = prepared.compute.evaluatedDemand
        var netFundingRequired = 0
        for (categoryID, entries) in prepared.entriesByCategory where !entries.isGoalOnly {
            let targetChange = try BudgetTemplateEngine.checkedSubtract(
                prepared.compute.evaluatedDemandByCategory[categoryID] ?? 0,
                prepared.currentBudgeted[categoryID] ?? 0
            )
            // Tracking income adds to Total Saved; expenses use it. Envelope
            // whole-month applies have no income categories in their scope.
            let cost = prepared.isTracking && prepared.categoryIsIncome[categoryID] == true
                ? try BudgetTemplateEngine.checkedSubtract(0, targetChange)
                : targetChange
            netFundingRequired = try BudgetTemplateEngine.checkedAdd(
                netFundingRequired,
                cost
            )
        }
        // To Budget / Total Saved is not subtracted here: it determines how
        // much of the requirement the apply can meet, not what was requested.
        let fundingRequired = max(0, netFundingRequired)
        var availableAfter = prepared.compute.leftover
        if prepared.isTracking {
            // The engine's remaining availability is an allocation input, not
            // tracking's displayed Total Saved. Project only the same visible
            // categories that trackingTotalSaved includes.
            availableAfter = prepared.initialAvailableBudget
            for write in prepared.compute.writes where includedTrackingCategoryIDs.contains(write.categoryID) {
                let delta = try BudgetTemplateEngine.checkedSubtract(
                    write.amount,
                    prepared.currentBudgeted[write.categoryID] ?? 0
                )
                let effect = prepared.categoryIsIncome[write.categoryID] == true
                    ? delta
                    : try BudgetTemplateEngine.checkedSubtract(0, delta)
                availableAfter = try BudgetFinancialCalculation.sum(
                    [availableAfter, effect], table: .tracking
                )
            }
        }
        return BudgetTemplateApplyPreview(
            modeIdentity: reviewRevision.modeIdentity,
            assigned: assigned,
            leftover: prepared.compute.leftover,
            isTrackingBudget: prepared.isTracking,
            currency: currency,
            categories: categories,
            released: released,
            evaluatedDemand: evaluatedDemand,
            fundingRequired: fundingRequired,
            stillNeeded: prepared.compute.clampShortfall,
            availableBefore: prepared.initialAvailableBudget,
            availableAfter: availableAfter,
            hasNonMoneyUpdates: hasNonMoneyUpdates,
            hasEligibleTemplates: !prepared.entriesByCategory.isEmpty,
            reviewRevision: reviewRevision,
            blocked: prepared.blocked.map { item in
                BudgetTemplateApplyPreview.BlockedCategory(
                    categoryID: item.categoryID,
                    name: names[item.categoryID] ?? item.categoryID,
                    reason: item.reason
                )
            },
            excludedCategoryIDs: command.excludedCategoryIDs.union(prepared.blocked.map(\.categoryID))
        )
    }

    static func budgetTemplatePlan(
        command: BudgetTemplateCommand,
        month: String,
        currentMonth: String?,
        today: String,
        skipAvailableClamp: Bool,
        goalDefOverrides: [String: String],
        skipStaleCheck: Bool,
        history: TemplateHistory = TemplateHistory(),
        collectBlocked: Bool = false,
        in database: isolated BudgetDatabase,
        db: Database
    ) throws -> BudgetTemplatePreparedPlan {
        let monthValue = try BudgetDatabase.actualMonthValue(month)
        let currentMonthValue = try BudgetDatabase.actualMonthValue(
            currentMonth ?? BudgetTemplateCalendar.currentMonthID()
        )
        let templateEngine = BudgetTemplateEngine(currency: try BudgetCurrencySQL.budgetCurrency(in: database, db: db))
        let table = try database.budgetTable(db: db)
        let columns = try database.requiredColumns(
            table: table.rawValue,
            required: ["month", "category", "amount"],
            db: db
        )
        let canWriteGoals = columns.contains("goal")
        var goalDefsRaw = try TemplateCategorySQL.readCategoryGoalDefsRaw(in: database, db: db)
        for (categoryID, json) in goalDefOverrides {
            goalDefsRaw[categoryID] = json
        }
        let categoryNames = try TemplateCategorySQL.templateCategoryNames(in: database, db: db)
        let categoryIsIncome = try TemplateCategorySQL.templateCategoryIsIncomeByID(in: database, db: db)
        let isTracking = table == .tracking
        let targeted = Set(
            command.categoryIDs
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
        )
        var scope: [String]
        if targeted.isEmpty, command.excludedCategoryIDs.isEmpty {
            scope = try TemplateCategorySQL.templateCategoryIDsInBudgetOrder(
                includeIncome: isTracking,
                includeHidden: false,
                in: database,
                db: db
            )
        } else if targeted.isEmpty {
            // A month run without some categories is Actual's
            // `apply-multiple-templates` over the rest. That handler reads
            // categories by `sort_order, id` across groups, not in budget
            // order, and the order decides priority clamps and the last
            // Remainder cent.
            let monthScope = Set(try TemplateCategorySQL.templateCategoryIDsInBudgetOrder(
                includeIncome: isTracking,
                includeHidden: false,
                in: database,
                db: db
            ))
            scope = try TemplateCategorySQL.templateCategoryIDsInCategoryOrder(in: database, db: db)
                .filter { monthScope.contains($0) }
        } else {
            scope = try TemplateCategorySQL.templateCategoryIDsInCategoryOrder(in: database, db: db)
                .filter { targeted.contains($0) }
        }
        // Excluded categories leave the scope entirely: no stale or template
        // validation, no budget or goal write, and their budget is not
        // returned to the available funds.
        scope.removeAll { command.excludedCategoryIDs.contains($0) }
        var blocked: [(categoryID: String, reason: BudgetTemplateApplyPreview.BlockedCategory.Reason)] = []

        if !skipStaleCheck {
            let staleSource = goalDefsRaw.filter { scope.contains($0.key) && goalDefOverrides[$0.key] == nil }
            let stale = try TemplateCategorySQL.staleNoteManagedTemplateCategories(
                goalDefsRaw: staleSource,
                in: database,
                db: db
            )
            if collectBlocked, !stale.isEmpty {
                let staleIDs = Set(stale.map(\.categoryID))
                blocked += scope.filter { staleIDs.contains($0) }.map { ($0, .staleNote) }
                scope.removeAll { staleIDs.contains($0) }
            } else if !stale.isEmpty {
                let described = stale
                    .map { (categoryNames[$0.categoryID] ?? $0.categoryID) + " — " + $0.reason }
                    .sorted()
                throw LocalFirstError.unsupportedTemplate(
                    "note-managed template definition(s) are stale relative to their category notes and were not applied: \(described.joined(separator: "; ")). Open the budget in Actual and apply templates once to refresh the stored definitions."
                )
            }
        }

        let force = command.mode == .overwrite || !targeted.isEmpty
        let currentBudgets = try BudgetCategoryValueSQL.categoryBudgets(month: YearMonth.id(packed: monthValue), in: database, db: db)
        let existingGoals = canWriteGoals
            ? try BudgetCategoryGoalSQL.goalCells(month: YearMonth.id(packed: monthValue), in: database, db: db)
                .compactMapValues(\.goal)
            : [:]

        var unsupported: [String] = []
        var categoryTemplates: [String: [BudgetTemplateEntry]] = [:]
        var orphanGoalCategoryIDs: [String] = []
        let initialAvailableBudget = try isTracking
            ? BudgetMonthSQL.trackingTotalSaved(month: YearMonth.id(packed: monthValue), history: history, in: database, db: db)
            : BudgetMonthSQL.envelopeToBudget(month: YearMonth.id(packed: monthValue), history: history, in: database, db: db)
        var availableBudget = initialAvailableBudget
        var incomeCatalog = try TemplateInputSQL.templateIncomeCatalog(in: database, db: db)
        let activeSchedules = try TemplateInputSQL.templateActiveSchedules(in: database, db: db)
        incomeCatalog.activeScheduleIDs = activeSchedules.ids
        incomeCatalog.activeScheduleNames = activeSchedules.names
        for categoryID in scope {
            let currentBudgeted = currentBudgets[categoryID]?.budgeted ?? 0
            guard let json = goalDefsRaw[categoryID] else {
                if existingGoals[categoryID] != nil {
                    orphanGoalCategoryIDs.append(categoryID)
                }
                continue
            }
            guard force || currentBudgeted == 0 else { continue }

            do {
                if let entries = try templateEngine.decodeSupportedEntries(json: json) {
                    try templateEngine.validatePercentageSources(
                        entries,
                        monthSources: incomeCatalog
                    )
                    try templateEngine.validateScheduleLinksAndPriorities(
                        entries,
                        activeScheduleNames: incomeCatalog.activeScheduleNames,
                        activeScheduleIDs: incomeCatalog.activeScheduleIDs
                    )
                    let activeEntries = entries.filter {
                        !BudgetTemplateEngine.isExpiredTarget($0, before: monthValue)
                    }
                    if activeEntries.isEmpty, !entries.isEmpty {
                        if existingGoals[categoryID] != nil {
                            orphanGoalCategoryIDs.append(categoryID)
                        }
                        continue
                    }
                    try templateEngine.validate(activeEntries, for: monthValue)
                    categoryTemplates[categoryID] = activeEntries
                    if !activeEntries.isGoalOnly {
                        availableBudget = try BudgetTemplateEngine.checkedAdd(
                            availableBudget,
                            currentBudgeted
                        )
                    }
                }
            } catch LocalFirstError.refusedChange(let sentence) {
                if collectBlocked {
                    blocked.append((categoryID, .refused(sentence)))
                    continue
                }
                // A month run has to say which category; a category run already does.
                let name = (categoryNames[categoryID] ?? categoryID).actualistCategoryNameParts.name
                throw LocalFirstError.refusedChange(targeted.isEmpty ? "\(name): \(sentence)" : sentence)
            } catch LocalFirstError.unsupportedTemplate(let reason) {
                if collectBlocked {
                    blocked.append((categoryID, .unsupported))
                    continue
                }
                unsupported.append(
                    "\(categoryNames[categoryID] ?? categoryID) (\(reason))"
                )
                continue
            } catch {
                if collectBlocked {
                    blocked.append((categoryID, .unsupported))
                    continue
                }
                unsupported.append(
                    "\(categoryNames[categoryID] ?? categoryID) (unreadable template definition)"
                )
                continue
            }
        }

        guard unsupported.isEmpty else {
            throw LocalFirstError.unsupportedTemplate(
                "categories use template types not supported yet: \(unsupported.sorted().joined(separator: ", "))"
            )
        }

        let (categories, monthSources) = try TemplateInputSQL.templateEngineInputs(
            categoryTemplates: categoryTemplates,
            monthValue: monthValue,
            today: today,
            categoryIsIncome: categoryIsIncome,
            previouslyBudgetedByCategory: currentBudgets.mapValues(\.budgeted),
            isTrackingBudget: isTracking,
            history: history,
            in: database,
            db: db
        )
        let compute = try templateEngine.computePlan(
            categories: categories,
            orderedCategoryIDs: scope.filter { categories[$0] != nil },
            monthValue: monthValue,
            availableBudget: availableBudget,
            monthSources: monthSources,
            currentMonthValue: currentMonthValue,
            skipAvailableClamp: skipAvailableClamp
        )
        if compute.writes.contains(where: { $0.longGoal == 1 }), !canWriteGoals {
            throw LocalFirstError.unsupportedTemplate(
                "goal writes require \(table.rawValue).goal"
            )
        }
        return BudgetTemplatePreparedPlan(
            compute: compute,
            currentBudgeted: currentBudgets.mapValues(\.budgeted),
            currentGoals: existingGoals,
            entriesByCategory: categoryTemplates,
            categoryIsIncome: categoryIsIncome,
            isTracking: isTracking,
            canWriteGoals: canWriteGoals,
            orphanGoalCategoryIDs: orphanGoalCategoryIDs,
            table: table,
            columns: columns,
            initialAvailableBudget: initialAvailableBudget,
            blocked: blocked
        )
    }

    private static func budgetTemplateReviewRevision(month: String, in database: isolated BudgetDatabase, db: Database) throws -> BudgetTemplateReviewRevision {
        let modeIdentity = try BudgetModeSQL.budgetModeIdentity(in: database, db: db)
        let watermark = try ReviewWatermarkSQL.crdtMessageWatermark(in: database, db: db)
        return BudgetTemplateReviewRevision(
            month: month,
            modeIdentity: modeIdentity,
            messageCount: watermark.messageCount,
            maxMessageTimestamp: watermark.maxMessageTimestamp
        )
    }

    static func validateBudgetTemplateReviewRevision(
        _ expected: BudgetTemplateReviewRevision?,
        in database: isolated BudgetDatabase,
        db: Database
    ) throws {
        guard let expected else { return }
        guard try budgetTemplateReviewRevision(month: expected.month, in: database, db: db) == expected else {
            throw LocalFirstError.budgetTemplateReviewStale
        }
    }
}
