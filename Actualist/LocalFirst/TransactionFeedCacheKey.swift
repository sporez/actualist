import Foundation

enum TransactionFeedCacheScope: Hashable, Sendable {
    case account(String)
    case spending
}

struct TransactionFeedCacheKey: Hashable, Sendable {
    let budgetID: String
    let scope: TransactionFeedCacheScope
    let query: TransactionFeedQuery

    var querySignature: TransactionQuerySignature { query.signature }

    static func account(
        budgetID: String,
        accountID: String,
        statusFilter: TransactionStatusFilter = .all
    ) -> Self {
        account(
            budgetID: budgetID,
            accountID: accountID,
            query: TransactionFeedQuery(status: statusFilter)
        )
    }

    static func account(
        budgetID: String,
        accountID: String,
        query: TransactionFeedQuery
    ) -> Self {
        Self(budgetID: budgetID, scope: .account(accountID), query: query)
    }

    static func spending(
        budgetID: String,
        statusFilter: TransactionStatusFilter = .all
    ) -> Self {
        spending(budgetID: budgetID, query: TransactionFeedQuery(status: statusFilter))
    }

    static func spending(
        budgetID: String,
        query: TransactionFeedQuery
    ) -> Self {
        Self(budgetID: budgetID, scope: .spending, query: query)
    }
}

// An extension keeps the synthesized memberwise initializer; the distinct label
// keeps `.account` / `.spending` unambiguous between the two scope enums.
extension TransactionFeedCacheKey {
    init(budgetID: String, queryScope: TransactionQueryScope, query: TransactionFeedQuery) {
        switch queryScope {
        case .account(let accountID):
            self = .account(budgetID: budgetID, accountID: accountID, query: query)
        case .spending:
            self = .spending(budgetID: budgetID, query: query)
        }
    }
}

struct TransactionFeedRequestIdentity: Sendable {
    struct Ticket: Hashable, Sendable {
        let sessionID: UUID
        let key: TransactionFeedCacheKey
        let revision: UInt64
    }

    private(set) var sessionID = UUID()
    private var nextRevision: UInt64 = 0
    private var latestRevisionByKey: [TransactionFeedCacheKey: UInt64] = [:]

    mutating func begin(for key: TransactionFeedCacheKey) -> Ticket {
        nextRevision &+= 1
        latestRevisionByKey[key] = nextRevision
        return Ticket(sessionID: sessionID, key: key, revision: nextRevision)
    }

    func accepts(_ ticket: Ticket) -> Bool {
        ticket.sessionID == sessionID && latestRevisionByKey[ticket.key] == ticket.revision
    }

    func accepts(_ tickets: [Ticket]) -> Bool {
        tickets.allSatisfy(accepts)
    }

    func keys(forBudget budgetID: String) -> Set<TransactionFeedCacheKey> {
        Set(latestRevisionByKey.keys.filter { $0.budgetID == budgetID })
    }

    mutating func resetSession() {
        sessionID = UUID()
        nextRevision = 0
        latestRevisionByKey = [:]
    }
}

/// One category's transactions for one month (Budget's category details).
struct CategoryFeedCacheKey: Hashable, Sendable {
    let budgetID: String
    let categoryID: String
    let month: String
}

/// The uncategorized transactions for one month.
struct UncategorizedFeedCacheKey: Hashable, Sendable {
    let budgetID: String
    let month: String
}
