import Foundation

/// The labels the app shows where a transaction has no category of its own.
/// Compare a category by its kind (`TransactionCategoryKind`), never by this
/// text: a user category can carry the same name.
enum BuiltInCategoryLabel: String, Equatable, Hashable, Sendable {
    case offBudget = "Off budget"
    case accountTransfer = "Account Transfer"
    case uncategorized = "Uncategorized"

    var text: String { rawValue }
}

/// What a transaction row's category text stands for.
enum TransactionCategoryKind: Equatable, Hashable, Sendable {
    case named
    case split
    case builtIn(BuiltInCategoryLabel)

    var builtInLabel: BuiltInCategoryLabel? {
        if case .builtIn(let label) = self { return label }
        return nil
    }
}
