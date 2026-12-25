import Foundation
import WidgetKit

/// The saved budget as it reads on one day.
struct ComplicationEntry: TimelineEntry {
    let date: Date
    let state: WatchBudgetState?
    /// Nil shows the first category. Only the category complication sets it.
    var categoryID: String?

    var budget: WatchBudget? { state?.budget }
    var theme: ActualistThemeOption { state?.theme ?? .actualPurple }

    /// False from the first day of a month until the phone sends that month's numbers.
    var isCurrentMonth: Bool { budget?.month == WidgetMonthID.current(now: date) }

    /// Another month's amount shows as a dash, never as this month's.
    func shown(_ amount: WatchAmount) -> WatchAmount {
        isCurrentMonth ? amount : WatchAmount(text: "–", compact: "–", tone: .zero)
    }

    func shown(_ fraction: Double?) -> Double? {
        isCurrentMonth ? fraction : nil
    }

    var elapsedFraction: Double? {
        budget.flatMap { WatchMonthPace.elapsedFraction(of: $0.month, now: date) }
    }

    /// The chosen category, or the first without a choice. Nil when the choice is gone.
    var category: WatchCategory? {
        let categories = budget?.categoryGroups.flatMap(\.categories) ?? []
        guard let categoryID else { return categories.first }
        return categories.first { $0.id == categoryID }
    }

    static func sample(at date: Date = Date()) -> ComplicationEntry {
        ComplicationEntry(date: date, state: .sample(now: date))
    }
}

enum ComplicationTimeline {
    /// One entry a day, because the pace mark moves daily, and one as the month ends.
    static func make(state: WatchBudgetState?, categoryID: String? = nil, now: Date = Date()) -> Timeline<ComplicationEntry> {
        let dates = [now] + WidgetMonthID.dailyBoundaries(after: now) + [WidgetMonthID.nextBoundary(after: now, graceInterval: 0)]
        return Timeline(
            entries: dates.map { ComplicationEntry(date: $0, state: state, categoryID: categoryID) }, policy: .atEnd
        )
    }
}

/// For the complications without a setting.
struct ComplicationProvider: TimelineProvider {
    func placeholder(in context: Context) -> ComplicationEntry { .sample() }

    func getSnapshot(in context: Context, completion: @escaping (ComplicationEntry) -> Void) {
        completion(context.isPreview ? .sample() : ComplicationEntry(date: Date(), state: WatchFileStore.live.loadState()))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<ComplicationEntry>) -> Void) {
        completion(ComplicationTimeline.make(state: WatchFileStore.live.loadState()))
    }
}
