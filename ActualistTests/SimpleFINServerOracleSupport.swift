import Foundation
@testable import Actualist

/// The SimpleFIN server contract (`scripts/simplefin-server-parity/`): every scenario's request,
/// the raw SimpleFIN Bridge answers, and the response Actual's own sync-server routes wrote.
struct SimpleFINServerFixture {
    static let domain = "SimpleFINServer"
    static let fileName = "simplefin-server-contract.json"

    struct Scenario {
        let id: String
        let route: String
        let requestBody: [String: Any]
        let secrets: [String: Any]
        let bridge: [String: Any]
        let bridgeCalls: [[String: Any]]
        let status: Int
        let bodyText: String
        let body: [String: Any]?

        var data: [String: Any]? { body?["data"] as? [String: Any] }
        var accountIDs: [String] { requestBody["accountId"] as? [String] ?? [] }
        var startDates: [String] { requestBody["startDate"] as? [String] ?? [] }
        var bridgeAccounts: [String: Any]? { bridge["accounts"] as? [String: Any] }

        /// The bridge's account-list answer as bytes, when it answered with JSON.
        var bridgeJSONText: String? {
            guard let answer = bridgeAccounts, answer["status"] as? Int == 200,
                  let body = answer["body"],
                  let data = try? JSONSerialization.data(withJSONObject: body) else { return nil }
            return String(decoding: data, as: UTF8.self)
        }

        /// The bridge's last answer to the account-list request as status and text: a redirect
        /// scenario lists the redirect first. Nil when the server never asked the bridge.
        var bridgeAnswerText: (statusCode: Int, text: String)? {
            let listed = bridge["accounts"]
            guard let answer = ((listed as? [Any])?.last ?? listed) as? [String: Any],
                  answer["throws"] == nil,
                  bridgeCalls.contains(where: { $0["method"] as? String == "GET" }) else { return nil }
            let text: String
            if let written = answer["text"] as? String {
                text = written
            } else if let body = answer["body"],
                      let data = try? JSONSerialization.data(withJSONObject: body, options: .fragmentsAllowed) {
                text = String(decoding: data, as: UTF8.self)
            } else {
                return nil
            }
            return (OracleJSON.int(answer["status"]) ?? 0, text)
        }

        /// The bridge's account-list answers in the order they were served: a redirect scenario
        /// lists each redirect before the page it points to.
        var bridgeAnswers: [StubHTTPEndpoint.Answer] {
            let listed = bridge["accounts"]
            let answers = (listed as? [[String: Any]]) ?? (listed as? [String: Any]).map { [$0] } ?? []
            return answers.map { answer in
                let text: String
                if let written = answer["text"] as? String {
                    text = written
                } else if let body = answer["body"],
                          let data = try? JSONSerialization.data(withJSONObject: body, options: .fragmentsAllowed) {
                    text = String(decoding: data, as: UTF8.self)
                } else {
                    text = ""
                }
                return StubHTTPEndpoint.Answer(
                    statusCode: OracleJSON.int(answer["status"]) ?? 0,
                    body: text,
                    location: answer["location"] as? String
                )
            }
        }

        /// Each account-list request Actual's server sent the bridge: where it went and whether the
        /// bridge's sign-in went along.
        var bridgeHops: [BridgeHop] {
            bridgeCalls.filter { $0["method"] as? String == "GET" }.map {
                BridgeHop(
                    origin: $0["origin"] as? String ?? "",
                    path: $0["path"] as? String ?? "",
                    signedIn: $0["authorization"] as? Bool ?? false
                )
            }
        }

        /// The query of the first account-list request Actual's server sent the bridge, as
        /// `name → values in order`.
        var bridgeQuery: [String: [String]] {
            let get = bridgeCalls.first { $0["method"] as? String == "GET" }
            var values: [String: [String]] = [:]
            for pair in get?["query"] as? [[String]] ?? [] where pair.count == 2 {
                values[pair[0], default: []].append(pair[1])
            }
            return values
        }
    }

    struct BridgeHop: Equatable, CustomStringConvertible {
        let origin: String
        let path: String
        let signedIn: Bool

        var description: String { "\(origin)\(path) signedIn=\(signedIn)" }

        /// A request the direct client sent, in the form the oracle records (a JavaScript
        /// `URL.origin`: the port only when it is not the scheme's default).
        init(_ request: URLRequest) {
            let url = request.url
            let scheme = url?.scheme ?? ""
            let port = url?.port.flatMap { $0 == (scheme == "https" ? 443 : 80) ? nil : ":\($0)" } ?? ""
            self.init(
                origin: "\(scheme)://\(url?.host ?? "")\(port)",
                path: url?.path ?? "",
                signedIn: request.value(forHTTPHeaderField: "Authorization") != nil
            )
        }

        init(origin: String, path: String, signedIn: Bool) {
            self.origin = origin
            self.path = path
            self.signedIn = signedIn
        }
    }

    let root: [String: Any]
    let scenarios: [Scenario]
    let fileID: String

    var ids: [String] { scenarios.map(\.id) }

    func scenario(_ id: String) throws -> Scenario {
        guard let scenario = scenarios.first(where: { $0.id == id }) else {
            throw OracleReplayError.unknownCase(id)
        }
        return scenario
    }

    static func load() throws -> SimpleFINServerFixture {
        let url = try ParityOraclePin.fixtureURL(domain).appending(path: fileName)
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw OracleReplayError.missingFixture(url.path)
        }
        let root = try OracleJSON.object(OracleJSONFileCache.jsonObject(at: url), fileName)
        let environment = try OracleJSON.object(root["environment"], "environment")
        let scenarios = try OracleJSON.objects(root["scenarios"], "scenarios").map { record in
            let response = try OracleJSON.object(record["response"], "response")
            return Scenario(
                id: try OracleJSON.string(record, "id"),
                route: try OracleJSON.string(record, "route"),
                requestBody: record["requestBody"] as? [String: Any] ?? [:],
                secrets: record["secrets"] as? [String: Any] ?? [:],
                bridge: record["bridge"] as? [String: Any] ?? [:],
                bridgeCalls: record["bridgeCalls"] as? [[String: Any]] ?? [],
                status: OracleJSON.int(response["status"]) ?? 0,
                bodyText: try OracleJSON.string(response, "bodyText"),
                body: response["body"] as? [String: Any]
            )
        }
        return SimpleFINServerFixture(root: root, scenarios: scenarios, fileID: try OracleJSON.string(environment, "fileId"))
    }
}

/// Flat `path → value` views of a transactions answer, so two answers compare field by field.
/// Rows are keyed by transaction id (and occurrence, for a repeated or missing id); row order is
/// not compared.
enum SimpleFINDownloadView {
    struct Row {
        let id: String?
        let day: String?
        let amount: String?
        let payee: String?
        let notes: String?
        let booked: Bool
        let currency: String?
    }

    struct Account {
        let errorCode: String?
        let balance: String?
        let startingBalance: Int?
        let rows: [Row]
    }

    /// `payeeAsPrepared` trims the payee and reads an empty one as none, as
    /// `BankSyncDownloadPreparation` does with either path's download.
    static func flatten(
        error: String?,
        accounts: [String: Account],
        accountIDs: [String],
        includeStartingBalance: Bool,
        payeeAsPrepared: Bool
    ) -> [String: String] {
        var values: [String: String] = ["error": error ?? "none"]
        guard error == nil else { return values }
        for accountID in accountIDs {
            guard let account = accounts[accountID] else {
                values["\(accountID)/download"] = "absent"
                continue
            }
            values["\(accountID)/error"] = account.errorCode ?? "none"
            values["\(accountID)/order"] = account.rows.map { $0.id ?? "(no id)" }.joined(separator: ",")
            values["\(accountID)/balance"] = account.balance ?? "none"
            if includeStartingBalance {
                values["\(accountID)/startingBalance"] = account.startingBalance.map(String.init) ?? "none"
            }
            var seen: [String: Int] = [:]
            for row in account.rows {
                let base = row.id ?? "(no id)"
                let occurrence = seen[base, default: 0]
                seen[base] = occurrence + 1
                let key = "\(accountID)/\(occurrence == 0 ? base : "\(base)#\(occurrence + 1)")"
                var payee = row.payee
                if payeeAsPrepared {
                    payee = payee?.trimmingCharacters(in: .whitespacesAndNewlines)
                    if payee?.isEmpty == true { payee = nil }
                }
                values["\(key)/day"] = row.day ?? "none"
                values["\(key)/amount"] = row.amount.map(decimalValue) ?? "none"
                values["\(key)/payee"] = payee ?? "none"
                values["\(key)/notes"] = row.notes ?? "none"
                values["\(key)/booked"] = String(row.booked)
                values["\(key)/currency"] = row.currency ?? "none"
            }
        }
        return values
    }

    /// What a client decoded or downloaded.
    static func accounts(_ response: SimpleFINTransactionsResponse) -> [String: Account] {
        response.downloads.mapValues { download in
            Account(
                errorCode: download.errorCode,
                balance: download.currentBalance?.amount,
                startingBalance: download.startingBalance,
                rows: download.transactions.map { transaction in
                    Row(
                        id: transaction.id,
                        day: transaction.dateUnixSeconds.map {
                            ActualDateOnly.dayID(from: Date(timeIntervalSince1970: TimeInterval($0)), timeZone: ActualDateOnly.utc)
                        },
                        amount: transaction.amount,
                        payee: transaction.payeeName,
                        notes: transaction.notes,
                        booked: transaction.booked == true,
                        currency: transaction.currency
                    )
                }
            )
        }
    }

    /// What Actual's server wrote, read straight from its JSON.
    static func accounts(oracleData data: [String: Any], accountIDs: [String]) -> [String: Account] {
        let errors = data["errors"] as? [String: [[String: Any]]] ?? [:]
        var accounts: [String: Account] = [:]
        for accountID in accountIDs {
            let entry = data[accountID] as? [String: Any]
            let errorCode = errors[accountID]?.first?["error_code"] as? String
            guard entry != nil || errorCode != nil else { continue }
            let balances = entry?["balances"] as? [[String: Any]] ?? []
            let balanceAmount = balances.first?["balanceAmount"] as? [String: Any]
            let all = (entry?["transactions"] as? [String: Any])?["all"] as? [[String: Any]] ?? []
            accounts[accountID] = Account(
                errorCode: errorCode,
                balance: text(balanceAmount?["amount"]),
                startingBalance: OracleJSON.int(entry?["startingBalance"]),
                rows: all.map { row in
                    let amount = row["transactionAmount"] as? [String: Any]
                    return Row(
                        id: row["transactionId"] as? String,
                        day: row["date"] as? String,
                        amount: text(amount?["amount"]),
                        payee: row["payeeName"] as? String,
                        notes: row["notes"] as? String,
                        booked: row["booked"] as? Bool == true,
                        currency: amount?["currency"] as? String
                    )
                }
            )
        }
        return accounts
    }

    /// A plain decimal compared by value, so the JSON number 12 and the text "12.0" a client keeps
    /// for it agree; anything else (a sign, spaces, a separator) is compared as written.
    static func decimalValue(_ text: String) -> String {
        guard text.range(of: #"^-?\d+(\.\d+)?$"#, options: .regularExpression) != nil,
              let value = Decimal(string: text, locale: Locale(identifier: "en_US_POSIX")) else { return text }
        return value.description
    }

    private static func text(_ value: Any?) -> String? {
        if let string = value as? String { return string }
        if let number = value as? NSNumber { return number.stringValue }
        return nil
    }

    static func mismatches(expected: [String: String], actual: [String: String]) -> [ReplayMismatch] {
        Set(expected.keys).union(actual.keys).sorted().compactMap { path in
            let left = expected[path] ?? "absent"
            let right = actual[path] ?? "absent"
            return left == right ? nil : ReplayMismatch(path: path, expected: left, actual: right)
        }
    }
}
