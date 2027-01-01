import Foundation

/// What Actual's query compiler makes of the text a filter compares with
/// (packages/loot-core/src/server/aql/compiler.ts `compileExpr` and `compileLiteral`). A value that starts
/// with `$` names a field of the transaction and one that starts with `:` a parameter that no filter supplies.
///
/// The text only ever picks an entry of `ActualTextField.byPath`. It never becomes SQL, a column or a path.
enum ActualTextOperand: Hashable, Sendable {
    /// Ordinary text, with every `\$` read as `$`.
    case text(String)
    case field(ActualTextField)
    /// Actual's query fails: the field does not exist or is not text, or a parameter is missing.
    case failing(String)

    init(_ value: String) {
        switch value.utf8.first {
        case UInt8(ascii: "$"):
            self = ActualTextField.byPath[String(value.dropFirst())].map(Self.field) ?? .failing(value)
        case UInt8(ascii: ":"):
            self = .failing(value)
        default:
            self = .text(Self.unescaped(value))
        }
    }

    /// `compileLiteral`: the one escape a query value has.
    static func unescaped(_ value: String) -> String {
        value.replacingOccurrences(of: "\\$", with: "$", options: .literal)
    }
}

/// A list whose filter Actual's query would fail on. It is an error, not an empty list.
struct ActualTextOperandError: LocalizedError, Equatable {
    let text: String

    var errorDescription: String? {
        "“\(text)” does not name text a transaction can be compared with. Change it in More Filters."
    }
}

/// One text field of Actual's query schema that can be reached from a transaction
/// (packages/loot-core/src/server/aql/schema/index.ts): its own fields, and those of the rows it refers to.
struct ActualTextField: Hashable, Sendable {
    enum PayeeLink: Hashable, Sendable { case transaction, schedule }
    enum AccountLink: Hashable, Sendable { case transaction, schedule, transfer(PayeeLink) }
    enum Owner: Hashable, Sendable {
        case transaction
        case account(AccountLink), accountGroup(AccountLink)
        case payee(PayeeLink)
        case category, categoryGroup
        case schedule, scheduleRule
    }

    enum Column: String, Hashable, Sendable {
        case notes, importedID = "imported_id", importedPayee = "imported_payee", rawSyncedData = "raw_synced_data"
        case name
        case accountID = "account_id", officialName = "official_name", accountSyncSource = "account_sync_source"
        case lastReconciled = "last_reconciled", lastSync = "last_sync", bankSyncStatus = "bank_sync_status"
        case goalDefinition = "goal_def", cleanupDefinition = "cleanup_def"
        case customUpcomingLength = "custom_upcoming_length"
        case stage, conditionsJoin = "conditions_op"
        /// Read from the schedule's amount condition.
        case amountOperation = "_amountOp"
    }

    let owner: Owner
    let column: Column

    static let accountName = Self(owner: .account(.transaction), column: .name)
    static let payeeName = Self(owner: .payee(.transaction), column: .name)
    static let categoryName = Self(owner: .category, column: .name)
    static let categoryGroupName = Self(owner: .categoryGroup, column: .name)

    /// Every field by the path a filter names it with.
    static let byPath: [String: Self] = {
        var fields: [String: Self] = [:]
        func add(_ prefix: String, _ owner: Owner, _ columns: [Column]) {
            for column in columns { fields[prefix + column.rawValue] = Self(owner: owner, column: column) }
        }
        func addAccount(_ prefix: String, _ link: AccountLink) {
            add(prefix, .account(link), [
                .name, .accountID, .officialName, .accountSyncSource, .lastReconciled, .lastSync, .bankSyncStatus,
            ])
            add(prefix + "account_group_id.", .accountGroup(link), [.name])
        }
        func addPayee(_ prefix: String, _ link: PayeeLink) {
            add(prefix, .payee(link), [.name])
            addAccount(prefix + "transfer_acct.", .transfer(link))
        }
        add("", .transaction, [.notes, .importedID, .importedPayee, .rawSyncedData])
        addAccount("account.", .transaction)
        addPayee("payee.", .transaction)
        add("category.", .category, [.name, .goalDefinition, .cleanupDefinition])
        add("category.group.", .categoryGroup, [.name])
        add("schedule.", .schedule, [.name, .customUpcomingLength, .amountOperation])
        add("schedule.rule.", .scheduleRule, [.stage, .conditionsJoin])
        addPayee("schedule._payee.", .schedule)
        addAccount("schedule._account.", .schedule)
        return fields
    }()

    /// The field in words, for a condition that compares with it.
    var title: String {
        let name = columnTitle
        return ownerTitle.map { "\($0) \(name)" } ?? name
    }

    private var ownerTitle: String? {
        switch owner {
        case .transaction: nil
        case .account(let link): Self.title(link)
        case .accountGroup(let link): Self.title(link) + " group"
        case .payee(.transaction): "payee"
        case .payee(.schedule): "schedule payee"
        case .category: "category"
        case .categoryGroup: "category group"
        case .schedule: "schedule"
        case .scheduleRule: "schedule rule"
        }
    }

    private static func title(_ link: AccountLink) -> String {
        switch link {
        case .transaction: "account"
        case .schedule: "schedule account"
        case .transfer(.transaction): "transfer account"
        case .transfer(.schedule): "schedule transfer account"
        }
    }

    private var columnTitle: String {
        switch column {
        case .notes: "notes"
        case .importedID: "imported ID"
        case .importedPayee: "imported payee"
        case .rawSyncedData: "bank sync data"
        case .name: "name"
        case .accountID: "bank ID"
        case .officialName: "official name"
        case .accountSyncSource: "bank sync provider"
        case .lastReconciled: "last reconciled time"
        case .lastSync: "last sync time"
        case .bankSyncStatus: "bank sync status"
        case .goalDefinition: "goal"
        case .cleanupDefinition: "cleanup"
        case .customUpcomingLength: "upcoming length"
        case .stage: "stage"
        case .conditionsJoin: "condition join"
        case .amountOperation: "amount comparison"
        }
    }
}
