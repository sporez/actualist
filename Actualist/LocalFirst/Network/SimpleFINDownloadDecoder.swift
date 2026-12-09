import Foundation

/// Decodes what the Actual server's SimpleFIN routes send: the account-keyed
/// `/simplefin/transactions` answer and the `/simplefin/accounts` list. Every
/// SimpleFIN download is read here, whichever transport produced it.
enum SimpleFINDownloadDecoder {
    /// A `/simplefin/accounts` answer. An `error_code` in it fails the request.
    static func decodeAccounts(from data: Data) throws -> [SimpleFINRemoteAccount] {
        let response: SimpleFINAccountsResponse
        do {
            response = try JSONDecoder.actual.decode(SimpleFINAccountsResponse.self, from: data)
        } catch {
            throw ActualAPIError.decoding
        }
        if let errorCode = response.data?.errorCode {
            throw ActualAPIError.serverRejected(
                status: nil,
                reason: ActualServerErrorCategory.classify(reason: errorCode, details: response.data?.errorType)
            )
        }
        return (response.data?.accounts ?? []).map { account in
            SimpleFINRemoteAccount(
                accountID: account.accountID,
                name: account.name,
                balance: account.balance?.text,
                currency: account.currency,
                institution: account.institution,
                orgName: account.org?.name,
                orgDomain: account.org?.domain ?? account.orgDomain,
                orgID: account.org?.id ?? account.orgID
            )
        }
    }

    /// Transaction responses are account-keyed maps, not a wrapper object, so
    /// decode dynamically: every key except `errors` is a remote account id.
    /// Top-level `errors` maps account ids to per-account failure entries.
    /// Actual's server nests the whole map under `{status, data}`; the keys
    /// are decoded from `data` when present, and from the top level
    /// otherwise.
    static func decodeTransactionsResponse(from data: Data) throws -> SimpleFINTransactionsResponse {
        guard let payload = try? JSONDecoder().decode(RawTransactionsPayload.self, from: data) else {
            throw ActualAPIError.decoding
        }
        if payload.isEmpty {
            return SimpleFINTransactionsResponse(downloads: [:], errorType: "NO_DATA", errorCode: "NO_DATA")
        }

        var downloads: [String: BankSyncAccountDownload] = [:]
        for (accountID, entry) in payload.accounts {
            guard let entry else {
                // Null entry: the bridge had nothing for this account.
                // Phase 3 maps the absence to `account-missing`.
                continue
            }
            var errorType = entry.errorType
            var errorCode = entry.errorCode
            if errorCode?.isEmpty != false, let firstError = payload.errors?[accountID]?.first {
                errorType = errorType ?? firstError.errorType
                errorCode = errorCode ?? firstError.errorCode
            }
            // Actual rejects a missing collection; [] is a successful empty download.
            if errorCode?.isEmpty != false, entry.transactions?.all == nil {
                errorType = "ACCOUNT_MISSING"
                errorCode = "ACCOUNT_MISSING"
            }
            let transactions = (entry.transactions?.all ?? []).map { transaction in
                BankSyncRemoteTransaction(
                    id: transaction.id,
                    dateUnixSeconds: transaction.date?.seconds,
                    amount: transaction.amount?.text,
                    currency: transaction.currency,
                    payeeName: transaction.payeeName,
                    notes: transaction.notes,
                    booked: transaction.booked?.value,
                    accountID: transaction.account,
                    rawFields: transaction.rawFields
                )
            }
            downloads[accountID] = BankSyncAccountDownload(
                transactions: transactions,
                currentBalance: entry.balances?
                    .compactMap { balance in
                        balance.balanceAmount?.amount?.text.map {
                            BankSyncDecimalBalance(
                                amount: $0,
                                currency: balance.balanceAmount?.currency
                            )
                        }
                    }
                    .first,
                startingBalance: entry.startingBalance?.intValue,
                errorType: errorType,
                errorCode: errorCode
            )
        }

        // Accounts that only appear in the batch error map still get an
        // (empty) download entry so callers see the failure, mirroring
        // loot-core's batch-error handling.
        if let batchErrors = payload.errors {
            for (accountID, errorList) in batchErrors {
                guard downloads[accountID] == nil, let error = errorList.first else {
                    continue
                }
                // An error-only entry still needs a transaction collection
                // to count as a successful download if its code is empty.
                let hasError = error.errorCode?.isEmpty == false
                downloads[accountID] = BankSyncAccountDownload(
                    transactions: [],
                    startingBalance: nil,
                    errorType: hasError ? error.errorType : "ACCOUNT_MISSING",
                    errorCode: hasError ? error.errorCode : "ACCOUNT_MISSING"
                )
            }
        }

        return SimpleFINTransactionsResponse(
            downloads: downloads,
            errorType: payload.errorType,
            errorCode: payload.errorCode
        )
    }

    private struct RawTransactionsPayload: Decodable {
        let isEmpty: Bool
        let accounts: [String: FlexibleAccountEntry?]
        let errors: [String: [FlexibleErrorEntry]]?
        let errorType: String?
        let errorCode: String?

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: DynamicKey.self)
            let dataKey = DynamicKey(stringValue: "data")!
            let payloadContainer = container.contains(dataKey)
                ? try container.nestedContainer(keyedBy: DynamicKey.self, forKey: dataKey)
                : container
            isEmpty = payloadContainer.allKeys.isEmpty
            var accountEntries: [String: FlexibleAccountEntry?] = [:]
            var batchErrors: [String: [FlexibleErrorEntry]]?
            var decodedErrorType: String?
            var decodedErrorCode: String?
            for key in payloadContainer.allKeys {
                if key.stringValue == "errors" {
                    batchErrors = try? payloadContainer.decodeIfPresent(
                        [String: [FlexibleErrorEntry]].self,
                        forKey: key
                    )
                } else if key.stringValue == "error_type" {
                    decodedErrorType = try? payloadContainer.decodeIfPresent(String.self, forKey: key)
                } else if key.stringValue == "error_code" {
                    decodedErrorCode = try? payloadContainer.decodeIfPresent(String.self, forKey: key)
                } else {
                    accountEntries[key.stringValue] = try? payloadContainer.decodeIfPresent(
                        FlexibleAccountEntry.self,
                        forKey: key
                    )
                }
            }
            accounts = accountEntries
            errors = batchErrors
            errorType = decodedErrorType
            errorCode = decodedErrorCode
        }
    }

    private struct DynamicKey: CodingKey {
        var stringValue: String
        var intValue: Int?

        init?(stringValue: String) {
            self.stringValue = stringValue
        }

        init?(intValue: Int) {
            return nil
        }
    }

    private struct FlexibleErrorEntry: Decodable {
        let errorType: String?
        let errorCode: String?

        enum CodingKeys: String, CodingKey {
            case errorType = "error_type"
            case errorCode = "error_code"
        }
    }

    private struct SimpleFINAccountsResponse: Decodable {
        let data: AccountsData?

        struct AccountsData: Decodable {
            let accounts: [FlexibleAccount]?
            let errorType: String?
            let errorCode: String?

            enum CodingKeys: String, CodingKey {
                case accounts
                case errorType = "error_type"
                case errorCode = "error_code"
            }
        }
    }

    /// Current sync-server forwards the raw SimpleFIN account (`id`, `org`),
    /// while normalized link DTOs use `account_id` and flattened organization
    /// fields. Accept both observed wire shapes. `balance` may be a JSON
    /// number or decimal string depending on the bridge/server version.
    private struct FlexibleAccount: Decodable {
        let accountID: String
        let name: String
        let balance: FlexibleString?
        let currency: String?
        let institution: String?
        let org: Org?
        let orgDomain: String?
        let orgID: String?

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            accountID = try container.decodeIfPresent(String.self, forKey: .accountID)
                ?? container.decode(String.self, forKey: .id)
            name = try container.decode(String.self, forKey: .name)
            balance = try container.decodeIfPresent(FlexibleString.self, forKey: .balance)
            currency = try container.decodeIfPresent(String.self, forKey: .currency)
            institution = try container.decodeIfPresent(String.self, forKey: .institution)
            org = try container.decodeIfPresent(Org.self, forKey: .org)
            orgDomain = try container.decodeIfPresent(String.self, forKey: .orgDomain)
            orgID = try container.decodeIfPresent(String.self, forKey: .orgID)
        }

        struct Org: Decodable {
            let name: String?
            let domain: String?
            let id: String?
        }

        enum CodingKeys: String, CodingKey {
            case id
            case accountID = "account_id"
            case name
            case balance
            case currency
            case institution
            case org
            case orgDomain
            case orgID = "orgId"
        }
    }

    /// `transactions.all` mirrors the GoCardless-style envelope loot-core
    /// consumes; `startingBalance` is the server-computed opening balance.
    private struct TransactionEnvelope: Decodable {
        let all: [FlexibleTransaction]?
    }

    private struct FlexibleAccountEntry: Decodable {
        let transactions: TransactionEnvelope?
        let balances: [FlexibleBalance]?
        let startingBalance: FlexibleNumber?
        let errorType: String?
        let errorCode: String?

        enum CodingKeys: String, CodingKey {
            case transactions
            case balances
            case startingBalance
            case errorType = "error_type"
            case errorCode = "error_code"
        }
    }

    private struct FlexibleBalance: Decodable {
        let balanceAmount: FlexibleBalanceAmount?
    }

    private struct FlexibleBalanceAmount: Decodable {
        let amount: FlexibleString?
        let currency: String?
    }

    /// Current sync-server normalizes bridge rows to `transactionId`, nested
    /// `transactionAmount.amount`, and a `YYYY-MM-DD` `date`. Retain raw
    /// bridge-style aliases for older/custom servers.
    private struct FlexibleTransaction: Decodable {
        let id: String?
        let amount: FlexibleString?
        let currency: String?
        let payeeName: String?
        let notes: String?
        let booked: SimpleFINFlexibleBool?
        let account: String?
        let date: FlexibleUnixSeconds?
        let rawFields: BankSyncRawFields

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            let rawID = try? container.decodeIfPresent(String.self, forKey: .id)
            let normalizedID = try? container.decodeIfPresent(String.self, forKey: .transactionID)
            id = rawID ?? normalizedID

            let rawAmount = try? container.decodeIfPresent(FlexibleString.self, forKey: .amount)
            let normalizedAmount = try? container.decodeIfPresent(
                TransactionAmount.self,
                forKey: .transactionAmount
            )
            amount = rawAmount ?? normalizedAmount?.amount
            currency = normalizedAmount?.currency
                ?? (try? container.decodeIfPresent(String.self, forKey: .currency))

            payeeName = (try? container.decodeIfPresent(String.self, forKey: .payeeName))
                ?? (try? container.decodeIfPresent(String.self, forKey: .payeeNameSnake))
            notes = (try? container.decodeIfPresent(String.self, forKey: .notes))
                ?? (try? container.decodeIfPresent(String.self, forKey: .memo))
            booked = (try? container.decodeIfPresent(SimpleFINFlexibleBool.self, forKey: .booked))
                ?? (try? container.decodeIfPresent(SimpleFINFlexibleBool.self, forKey: .cleared))
            account = try? container.decodeIfPresent(String.self, forKey: .account)
            date = (try? container.decodeIfPresent(FlexibleUnixSeconds.self, forKey: .date))
                ?? (try? container.decodeIfPresent(FlexibleUnixSeconds.self, forKey: .posted))
                ?? (try? container.decodeIfPresent(FlexibleUnixSeconds.self, forKey: .transactedAt))
            rawFields = (try? BankSyncRawFields(from: decoder)) ?? BankSyncRawFields()
        }

        private struct TransactionAmount: Decodable {
            let amount: FlexibleString?
            let currency: String?
        }

        enum CodingKeys: String, CodingKey {
            case id
            case transactionID = "transactionId"
            case amount
            case transactionAmount
            case currency
            case payeeName
            case payeeNameSnake = "payee_name"
            case notes
            case memo
            case booked
            case cleared
            case account
            case date
            case posted
            case transactedAt = "transacted_at"
        }
    }

    private struct FlexibleNumber: Decodable {
        let intValue: Int?

        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            if let value = try? container.decode(Int.self) {
                intValue = value
            } else if let value = try? container.decode(Double.self) {
                intValue = Int(value)
            } else if let text = try? container.decode(String.self),
                      let value = Double(text) {
                intValue = Int(value)
            } else {
                intValue = nil
            }
        }
    }
}
