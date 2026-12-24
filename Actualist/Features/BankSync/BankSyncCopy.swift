import Foundation

/// Shared copy for the Bank Sync screen. Kept out of the views so the
/// decision-log wording (server-shared connection, never a token) lives in
/// one place.
enum BankSyncCopy {
    static let privacyLinkNotice = "Turn off Sample Values to link or unlink accounts."

    /// When the last result already explains a whole-request failure, its
    /// generic or server-down account rows read "Not synced".
    /// Enable Banking consent is renewed only in the Actual web app.
    static func statusText(
        durableStatus: String?,
        lastRunFailure: BankSyncWholeRequestFailure? = nil,
        provider: BankSyncProviderKind? = nil
    ) -> String? {
        guard let durableStatus, durableStatus != "ok" else {
            return nil
        }
        if durableStatus == "failed", lastRunFailure != nil {
            return "Not synced"
        }
        if durableStatus == ActualBankSyncDurableStatus.serverDown.rawValue, lastRunFailure == .serverDown {
            return "Not synced"
        }
        switch durableStatus {
        case "pending", "sync-requested":
            return nil
        case "attention-required":
            return "Needs attention"
        case "reauth-required":
            return provider == .enableBanking ? "Reconnect in Actual web app" : "Reconnect required"
        case "not-configured":
            return "Not set up on server"
        case "rate-limit-exceeded":
            return "Rate limited"
        case "timed-out":
            return "Timed out"
        case ActualBankSyncDurableStatus.serverDown.rawValue:
            return "Server couldn’t be reached"
        case "account-missing":
            return "Account missing at bank"
        default:
            return "Failed"
        }
    }

    /// Actual's server reports some lost Enable Banking consents (a revoked
    /// session) as a plain failure, so the status stays `failed`, as Actual
    /// stores it. A failed Enable Banking account adds where to reconnect.
    static func failedHint(durableStatus: String?, provider: BankSyncProviderKind?) -> String? {
        guard provider == .enableBanking,
              durableStatus == ActualBankSyncDurableStatus.failed.rawValue else {
            return nil
        }
        return "If this keeps happening, reconnect it in the Actual web app."
    }

    static func statusColorKind(durableStatus: String?, isLinked: Bool) -> BankSyncAccountLine.StatusColorKind {
        guard isLinked else {
            return .none
        }
        switch durableStatus {
        case nil, "ok":
            return .healthy
        case "pending", "sync-requested":
            return .pending
        default:
            return .failed
        }
    }

    /// The sheet footer of a linked account.
    static func linkedFooter(provider: BankSyncProviderKind?, durableStatus: String?) -> String {
        switch provider {
        case .simpleFIN:
            return "Unlinking keeps this account’s transactions. Only the bank connection is removed."
        case .enableBanking:
            if durableStatus == ActualBankSyncDurableStatus.reauthRequired.rawValue {
                return "Your bank needs you to sign in again. Reconnect this account in the Actual web app, then sync here."
            }
            if let hint = failedHint(durableStatus: durableStatus, provider: provider) {
                return "Bank Sync failed for this account. " + hint
            }
            return "This account syncs through Enable Banking. Link, reconnect or unlink it in the Actual web app."
        case nil:
            return "This account is linked through another bank provider. Unlink it in the Actual web app first."
        }
    }

    /// Why the link sheet lists no SimpleFIN accounts. Enable Banking links
    /// are made in the Actual web app.
    static func linkUnavailableText(enableBanking: BankSyncServerSupport?) -> String {
        let simpleFIN = "Bank accounts cannot be linked because your server is not set up for SimpleFIN."
        guard enableBanking == .configured else { return simpleFIN }
        return simpleFIN + " To link this account to Enable Banking, use the Actual web app."
    }

    struct Connections {
        let title: String
        let text: String
        let footer: String?
    }

    static func connections(
        support: BankSyncServerSupport?, hasDeviceKey: Bool, enableBanking: BankSyncServerSupport? = nil,
        hasWallet: Bool = false, isDemoMode: Bool
    ) -> Connections {
        var names: [String] = []
        let simple = support == .configured || hasDeviceKey
        let enable = enableBanking == .configured
        if simple { names.append("SimpleFIN") }
        if enable { names.append("Enable Banking") }
        if hasWallet { names.append("Apple Wallet") }
        let footer: String?
        if !hasWallet || isDemoMode {
            footer = connectionFooter(
                support: support, hasDeviceKey: hasDeviceKey, enableBanking: enableBanking, isDemoMode: isDemoMode
            )
        } else if simple && support != .configured {
            footer = (enable ? "Enable Banking syncs through your Actual server. " : "")
                + "SimpleFIN and Apple Wallet sync on this device."
        } else if simple || enable {
            let server = simple && enable ? "SimpleFIN and Enable Banking sync" : (simple ? "SimpleFIN syncs" : "Enable Banking syncs")
            footer = server + " through your Actual server. Apple Wallet syncs on this device."
        } else {
            footer = "Apple Wallet syncs on this device. You can also connect other banks with SimpleFIN."
        }
        return Connections(
            title: names.count > 1 ? "Connections" : "Connection",
            text: isDemoMode ? "Unavailable in demo mode" : (names.isEmpty ? "Not connected" : names.joined(separator: ", ")),
            footer: footer
        )
    }

    private static func connectionFooter(
        support: BankSyncServerSupport?,
        hasDeviceKey: Bool,
        enableBanking: BankSyncServerSupport? = nil,
        isDemoMode: Bool
    ) -> String? {
        if isDemoMode {
            return "Demo budgets never contact a server, so Bank Sync is unavailable."
        }
        if enableBanking == .configured, support == .configured {
            return "This app and the Actual web app share the same server connection. Link Enable Banking accounts in the Actual web app."
        }
        switch support {
        case .configured:
            return "This app and the Actual web app share the same server connection."
        case .notConfigured:
            if hasDeviceKey {
                return deviceTokenFooter
            }
            return "Your server is not set up for SimpleFIN. Set it up on the server, or paste a setup token below."
        case .unsupported, nil:
            if hasDeviceKey {
                return deviceTokenFooter
            }
            return "Your Actual server does not support SimpleFIN. Paste a setup token below instead."
        }
    }

    /// The Accounts footer. A tap links SimpleFIN accounts only, so a server
    /// that serves Enable Banking alone points to the Actual web app instead.
    static func accountsFooter(
        support: BankSyncServerSupport?,
        hasDeviceKey: Bool,
        enableBanking: BankSyncServerSupport?
    ) -> String {
        let canLinkSimpleFIN = support == .configured || hasDeviceKey
        if !canLinkSimpleFIN, enableBanking == .configured {
            return "Tap an account to see how it syncs. Link Enable Banking accounts in the Actual web app."
        }
        return "Tap an account to link it to a bank account or unlink it."
    }

    static let deviceTokenFooter = "Connected on this device only. The Actual web app cannot refresh these links."

    static func dayText(_ dayID: String) -> String {
        guard dayID.count == 8 else {
            return dayID
        }
        let iso = "\(dayID.prefix(4))-\(dayID.dropFirst(4).prefix(2))-\(dayID.suffix(2))"
        return ActualDateDisplay.mediumDay(iso) ?? iso
    }

    static func matchChangeText(_ change: BankSyncReview.MatchChange) -> String {
        switch change.field {
        case .bankIDAttached:
            return "Link to bank import"
        case .bankIDReplaced:
            return "Replace earlier bank import"
        case .bankIDRemoved:
            return "Unlink from earlier bank import"
        case .payee:
            return "Payee: \(value(change.oldValue, empty: "None")) → \(value(change.newValue, empty: "None"))"
        case .newPayee:
            return "Payee: None → \(value(change.newValue, empty: "None")) (new payee)"
        case .date:
            return "Date: \(dayText(change.oldValue ?? "")) → \(dayText(change.newValue ?? ""))"
        case .category:
            return "Category: \(value(change.oldValue, empty: "Uncategorized")) → \(value(change.newValue, empty: "Uncategorized"))"
        case .bankPayee:
            // A blank stored bank payee becomes none: nothing a reader sees changes.
            if change.oldValue?.isEmpty == true, change.newValue == nil {
                return "Clear the blank bank payee"
            }
            return "Bank payee: \(quoted(change.oldValue)) → \(quoted(change.newValue))"
        case .notes:
            return "Notes: \(quoted(change.oldValue)) → \(quoted(change.newValue))"
        case .cleared:
            return "Cleared: \(boolText(change.oldValue)) → \(boolText(change.newValue))"
        case .splitChildrenCleared:
            let count = Int(change.newValue ?? "") ?? 0
            return "Mark \(CountedNoun.text(count, "split transaction")) cleared"
        }
    }

    private static func value(_ raw: String?, empty fallback: String) -> String {
        guard let raw, !raw.isEmpty else {
            return fallback
        }
        return raw
    }

    private static func quoted(_ raw: String?) -> String {
        guard let raw, !raw.isEmpty else {
            return "None"
        }
        return "“\(raw)”"
    }

    private static func boolText(_ raw: String?) -> String {
        raw == "true" ? "Yes" : "No"
    }

    static func problemSummary(_ problems: [BankSyncReview.Problem]) -> String? {
        guard !problems.isEmpty else {
            return nil
        }
        let counts = Dictionary(grouping: problems, by: \.message)
            .mapValues(\.count)
        return counts.keys.sorted().map { message in
            "\(counts[message] ?? 0)× \(message)"
        }.joined(separator: " · ")
    }

    static func backgroundSyncFooter(
        support: BankSyncServerSupport?,
        enableBanking: BankSyncServerSupport? = nil,
        hasDeviceKey: Bool = false,
        phase: BankSyncViewModel.Phase,
        hasWallet: Bool = false,
        isDemoMode: Bool
    ) -> String {
        if isDemoMode {
            return "Unavailable in demo mode."
        }
        if phase == .idle || phase == .loading {
            return "Checking your server…"
        }
        guard hasWallet || support == .configured || enableBanking == .configured || hasDeviceKey else {
            return "Works when SimpleFIN or Enable Banking is set up on your Actual server, or a SimpleFIN key is saved on this device."
        }
        let hours = Int(SimpleFINRequestLimits.minimumBackgroundInterval / 3_600)
        let pacing: String
        if support == .configured {
            pacing = " SimpleFIN accounts download at most every \(hours) hours."
        } else if hasDeviceKey {
            pacing = " SimpleFIN uses the key saved on this device, at most every \(hours) hours."
        } else {
            pacing = ""
        }
        if hasWallet {
            return "Syncs this budget’s linked accounts, including Apple Wallet, in the background.\(pacing)"
        }
        return "After a background sync, Actualist downloads transactions from this budget’s linked bank accounts.\(pacing) You will not get a notification."
    }

    /// "Sync All · 2h ago" / "Background sync · just now".
    static func lastRunCaption(_ run: BankSyncLastRun, now: Date) -> String {
        let age = CompactAgeText.text(since: run.finishedAt, now: now)
        switch run.trigger {
        case .manual: return "Sync All · \(age)"
        case .account: return age
        case .background: return "Background sync · \(age)"
        }
    }

}
