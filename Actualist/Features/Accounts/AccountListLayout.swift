import Foundation

enum AccountListLayout {
    struct Section: Equatable, Sendable, Identifiable {
        var kind: Kind
        var buckets: [Bucket]

        var id: Kind { kind }

        var accounts: [AccountDisplay] {
            buckets.flatMap(\.accounts)
        }

        var totalMinorUnits: Int {
            accounts.reduce(0) { $0 + ($1.balance ?? 0) }
        }

        var showsGroupHeaders: Bool {
            buckets.contains { $0.group != nil }
        }

        /// Section total, or a sample value seeded by the section's accounts.
        func totalText(currency: BudgetCurrency, privacyEnabled: Bool) -> String {
            PrivacyDisplay.text(
                totalMinorUnits,
                enabled: privacyEnabled,
                seed: "account-section-\(kind.title)-\(accounts.map(\.id).joined(separator: "-"))",
                currency: currency,
                maximumDollars: 15_000
            )
        }
    }

    static func balanceText(_ row: AccountDisplay, currency: BudgetCurrency, privacyEnabled: Bool) -> String {
        PrivacyDisplay.text(
            row.balance,
            enabled: privacyEnabled,
            seed: "account-balance-\(row.account.id)",
            currency: currency,
            maximumDollars: 15_000
        )
    }

    enum Kind: String, Equatable, Sendable, Hashable {
        case budget
        case offBudget
        case closed

        var title: String {
            switch self {
            case .budget: "Budget Accounts"
            case .offBudget: "Off Budget"
            case .closed: "Closed"
            }
        }
    }

    struct Bucket: Equatable, Sendable, Identifiable {
        var group: ActualAccountGroup?
        var accounts: [AccountDisplay]

        var id: String { group?.id ?? "ungrouped" }
    }

    static func openDefault(in displays: [AccountDisplay], id: String?) -> ActualAccount? {
        guard let id else { return nil }
        return displays.first { $0.id == id && !$0.account.closed }?.account
    }

    /// "First in Order" follows Accounts, including section and group boundaries.
    static func firstOpenAccount(
        displays: [AccountDisplay],
        groups: [ActualAccountGroup],
        preferredIDs: [String]
    ) -> ActualAccount? {
        sections(displays: displays, groups: groups, preferredIDs: preferredIDs)
            .lazy.flatMap(\.accounts).first { !$0.account.closed }?.account
    }

    static func sections(
        displays: [AccountDisplay],
        groups: [ActualAccountGroup],
        preferredIDs: [String]
    ) -> [Section] {
        let liveGroups = groups.sorted { lhs, rhs in
            if lhs.sortOrder != rhs.sortOrder {
                return lhs.sortOrder < rhs.sortOrder
            }
            return lhs.id < rhs.id
        }
        let liveGroupIDs = Set(liveGroups.map(\.id))

        let groupedAccountIDs = Set(
            displays.compactMap { display -> String? in
                guard let groupID = display.account.accountGroupId,
                      liveGroupIDs.contains(groupID) else {
                    return nil
                }
                return display.account.id
            }
        )
        // Group headers carry rename, delete and reorder, so a group with no open account
        // still shows as an empty header in Budget Accounts (Closed lists no groups).
        let emptyGroups = liveGroups.filter { group in
            !displays.contains { !$0.account.closed && $0.account.accountGroupId == group.id }
        }

        return Kind.allCases.compactMap { kind in
            let members = displays.filter { display in
                belongs(display.account, to: kind)
            }
            // Closed accounts are one flat list, as in Actual's sidebar (`useSidebarAccountTree`).
            if kind == .closed {
                guard !members.isEmpty else { return nil }
                return Section(
                    kind: kind,
                    buckets: [Bucket(
                        group: nil,
                        accounts: AccountOrderPreference.ordered(members, preferredIDs: preferredIDs)
                    )]
                )
            }
            let includeEmptyGroups = kind == .budget && !emptyGroups.isEmpty
            guard !members.isEmpty || includeEmptyGroups else {
                return nil
            }

            let hasGroupedMember = members.contains { groupedAccountIDs.contains($0.account.id) }
            if !hasGroupedMember && !includeEmptyGroups {
                return Section(
                    kind: kind,
                    buckets: [
                        Bucket(
                            group: nil,
                            accounts: AccountOrderPreference.ordered(
                                members,
                                preferredIDs: preferredIDs
                            )
                        )
                    ]
                )
            }

            // Ungrouped accounts lead the section, as in Actual's grouped
            // sidebar (`useSidebarAccountTree`), so a headerless bucket never
            // reads as part of the group above it.
            var buckets: [Bucket] = []
            let ungrouped = members.filter { display in
                !groupedAccountIDs.contains(display.account.id)
            }
            if !ungrouped.isEmpty {
                buckets.append(
                    Bucket(
                        group: nil,
                        accounts: AccountOrderPreference.ordered(
                            ungrouped,
                            preferredIDs: preferredIDs
                        )
                    )
                )
            }

            for group in liveGroups {
                let groupMembers = members.filter { $0.account.accountGroupId == group.id }
                if groupMembers.isEmpty {
                    if includeEmptyGroups, emptyGroups.contains(where: { $0.id == group.id }) {
                        buckets.append(Bucket(group: group, accounts: []))
                    }
                    continue
                }
                buckets.append(
                    Bucket(
                        group: group,
                        accounts: AccountOrderPreference.ordered(
                            groupMembers,
                            preferredIDs: preferredIDs
                        )
                    )
                )
            }

            return Section(kind: kind, buckets: buckets)
        }
    }

    /// The persisted account order after moving rows within one bucket, or
    /// nil when the move does not fit that bucket. Every account is listed in
    /// displayed order so flat consumers of the preference match this layout.
    static func preferredIDs(
        in sections: [Section],
        kind: Kind,
        bucketID: Bucket.ID,
        fromOffsets source: IndexSet,
        toOffset destination: Int
    ) -> [String]? {
        guard let bucket = sections.first(where: { $0.kind == kind })?
            .buckets.first(where: { $0.id == bucketID }) else {
            return nil
        }
        let ids = bucket.accounts.map(\.id)
        guard !source.isEmpty,
              source.allSatisfy({ ids.indices.contains($0) }),
              (0...ids.count).contains(destination) else {
            return nil
        }

        let moving = source.map { ids[$0] }
        var remaining = ids.enumerated()
            .filter { !source.contains($0.offset) }
            .map(\.element)
        remaining.insert(
            contentsOf: moving,
            at: destination - source.count(in: 0..<destination)
        )

        return sections.flatMap { section in
            section.buckets.flatMap { candidate in
                section.kind == kind && candidate.id == bucketID
                    ? remaining
                    : candidate.accounts.map(\.id)
            }
        }
    }

    private static func belongs(_ account: ActualAccount, to kind: Kind) -> Bool {
        switch kind {
        case .budget:
            return !account.closed && !account.offbudget
        case .offBudget:
            return !account.closed && account.offbudget
        case .closed:
            return account.closed
        }
    }
}

extension AccountListLayout.Kind: CaseIterable {}
