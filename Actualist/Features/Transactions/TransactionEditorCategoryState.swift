import Foundation

struct TransactionEditorCategoryState: Equatable, Sendable {
    private(set) var selectedCategoryID: String?
    private(set) var selectedCategoryFallbackName: String?
    /// Set only when the row was read with no category of its own. A category
    /// the user picks or names never sets it, whatever its name.
    private(set) var builtInLabel: BuiltInCategoryLabel?

    init(categoryID: String? = nil, fallbackName: String? = nil, builtInLabel: BuiltInCategoryLabel? = nil) {
        selectedCategoryID = categoryID
        selectedCategoryFallbackName = fallbackName
        self.builtInLabel = builtInLabel
    }

    mutating func clear() {
        selectedCategoryID = nil
        selectedCategoryFallbackName = nil
        builtInLabel = nil
    }

    mutating func selectCategory(id: String, name: String?) {
        selectedCategoryID = id
        selectedCategoryFallbackName = name
        builtInLabel = nil
    }

    mutating func resolveNames(_ namesByID: [String: String]) {
        guard let id = selectedCategoryID, let name = namesByID[id] else { return }
        selectedCategoryFallbackName = name
    }
}
