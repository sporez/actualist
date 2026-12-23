@MainActor
protocol BankSyncRunRepositoryProtocol: Sendable {
    func downloadBankSyncRun(
        accountIDs: [String],
        budgetID: String,
        omitsUnconfiguredSimpleFIN: Bool,
        beforeSimpleFINRequest: (@MainActor () async throws -> Void)?,
        enableBankingDeadline: ContinuousClock.Instant?
    ) async throws -> BankSyncDownloadRun
}

struct BankSyncDownloadRun: Sendable {
    /// In requested order. An account without a plan was not downloaded:
    /// its SimpleFIN batch failed, or a background deadline came first.
    var plans: [BankSyncReview.AccountPlan]
    /// The SimpleFIN part failed while Enable Banking accounts were in the
    /// same run. Those accounts' statuses are already recorded and they
    /// have no plan. A run with only SimpleFIN accounts throws instead.
    var simpleFINFailure: (any Error)?
    /// Neither the server nor this device can serve SimpleFIN, and the
    /// caller asked for its accounts to be left out.
    var omittedSimpleFIN = false

    typealias Plan = BankSyncReview.AccountPlan
    var destinations: [String: Set<String>] = [:]
    var reconcile: (@MainActor @Sendable (Plan) async throws -> Plan)?

    /// Dependencies affect writes only. Publication still follows the requested order.
    func saveOrder(_ selected: [Plan]) -> [Plan] {
        let byID = Dictionary(uniqueKeysWithValues: selected.map { ($0.link.accountID, $0) })
        return Self.orderedIDs(selected.map { $0.link.accountID }, destinations: destinations).compactMap { byID[$0] }
    }

    /// Collapse each cycle by treating only one-way reachability as a prerequisite.
    /// Taking the first eligible account preserves the incoming order within a cycle.
    static func orderedIDs(_ ids: [String], destinations: [String: Set<String>]) -> [String] {
        let included = Set(ids)
        var reachable = destinations.mapValues { $0.intersection(included) }
        for via in ids {
            guard let next = reachable[via], !next.isEmpty else { continue }
            for source in ids where reachable[source]?.contains(via) == true {
                reachable[source]?.formUnion(next)
            }
        }
        var remaining = ids
        var result: [String] = []
        while let index = remaining.firstIndex(where: { target in
            !remaining.contains { source in
                reachable[source]?.contains(target) == true && reachable[target]?.contains(source) != true
            }
        }) {
            result.append(remaining.remove(at: index))
        }
        return result
    }
}
