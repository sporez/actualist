import AppIntents
import WidgetKit

struct CategoryComplicationIntent: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "Category"
    static let description = IntentDescription("Choose the category to show.")

    /// Nil shows the first category.
    @Parameter(title: "Category")
    var category: WatchCategoryEntity?
}

struct WatchCategoryEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Category"
    static let defaultQuery = WatchCategoryQuery()

    let id: String
    let name: String
    let group: String?

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)", subtitle: group.map { "\($0)" })
    }
}

struct WatchCategoryQuery: EntityQuery {
    func entities(for identifiers: [String]) async throws -> [WatchCategoryEntity] {
        let saved = Dictionary(Self.saved().map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        // Leaving out a deleted category would clear the setting, and the complication would
        // then show the first category's balance in its place.
        return identifiers.map { saved[$0] ?? WatchCategoryEntity(id: $0, name: "Category unavailable", group: nil) }
    }

    func suggestedEntities() async throws -> [WatchCategoryEntity] { Self.saved() }

    static func saved() -> [WatchCategoryEntity] {
        (WatchFileStore.live.loadState()?.budget?.categoryGroups ?? []).flatMap { group in
            group.categories.map { WatchCategoryEntity(id: $0.id, name: $0.name, group: group.name) }
        }
    }
}

struct CategoryComplicationProvider: AppIntentTimelineProvider {
    /// Only an empty list lets a person choose the category on watchOS 26.
    func recommendations() -> [AppIntentRecommendation<CategoryComplicationIntent>] { [] }

    func placeholder(in context: Context) -> ComplicationEntry { .sample() }

    func snapshot(for configuration: CategoryComplicationIntent, in context: Context) async -> ComplicationEntry {
        let state = WatchFileStore.live.loadState()
        if context.isPreview, state?.budget == nil { return .sample() }
        return ComplicationEntry(date: Date(), state: state, categoryID: configuration.category?.id)
    }

    func timeline(for configuration: CategoryComplicationIntent, in context: Context) async -> Timeline<ComplicationEntry> {
        ComplicationTimeline.make(state: WatchFileStore.live.loadState(), categoryID: configuration.category?.id)
    }
}
