import Foundation

/// Actual v26.12.0 xmlcamt2json and parseCAMT. A batch contributes one
/// transaction per detail, without reusing the entry's ID on each payment.
enum ImportCAMTParser {
    static func rows(
        from data: Data, settings: ImportSettings, maxRows: Int
    ) throws -> [TransactionCSVImportRow] {
        let entries = try ImportCAMTDocument.entries(in: data, maxRows: maxRows)
        var rows: [TransactionCSVImportRow] = []
        var line = 0
        for entry in entries {
            try Task.checkCancellation()
            // DtTm contributes its local calendar day, regardless of offset.
            let day = entry.valueDay.isEmpty ? entry.bookingDay : entry.valueDay
            guard !entry.duplicateDay, day.utf8.count == 10,
                  PackedDate.validatedISO(PackedDate.packed(fromISO: day)) == day else {
                throw TransactionCSVImportError.invalidRow(line: line + 1, reason: .invalidCAMTDate)
            }
            let debit: Bool
            switch entry.direction {
            case "DBIT": debit = true
            case "CRDT": debit = false
            default: throw TransactionCSVImportError.invalidRow(line: line + 1, reason: .invalidCAMTDirection)
            }
            let batch = entry.details.count > 1
            let firstLine = line + 1
            var total = Decimal.zero
            for index in 0..<max(1, entry.details.count) {
                line += 1
                if line.isMultiple(of: 256) { try Task.checkCancellation() }
                let detail = entry.details.isEmpty ? ImportCAMTDocument.Detail() : entry.details[index]
                let cents: Int
                let isDebit: Bool
                if batch {
                    let direction = detail.direction ?? entry.direction
                    guard let currency = entry.currency, !currency.isEmpty,
                          let amount = detail.transactionAmount ?? detail.directAmount,
                          amount.currency == currency, direction == "DBIT" || direction == "CRDT",
                          let value = minorUnits(amount.text, debit: direction == "DBIT") else {
                        throw TransactionCSVImportError.invalidRow(line: line, reason: .ambiguousBookedAmount)
                    }
                    cents = value
                    isDebit = direction == "DBIT"
                    total += Decimal(value)
                } else {
                    guard let value = minorUnits(entry.amount, debit: debit) else {
                        throw TransactionCSVImportError.invalidRow(line: line, reason: .invalidCAMTAmount)
                    }
                    cents = value
                    isDebit = debit
                }
                // Validate every transaction before applying the account's cutoff.
                if let start = settings.startDate, day < start { continue }

                var payee = (isDebit ? detail.creditor : detail.debtor) ?? ""
                var notes = detail.remittance ?? ""
                if !batch {
                    if payee.isEmpty { payee = entry.information }
                    if notes.isEmpty && !JavaScriptText.identical(entry.information, payee) {
                        notes = entry.information
                    }
                    if payee.isEmpty && notes.isEmpty { notes = entry.reference }
                    if !notes.isEmpty && payee.range(of: notes, options: .literal) != nil { notes = "" }
                }
                // With no memo, Swap keeps the original payee and clears the notes.
                if settings.swapPayeeAndMemo && !notes.isEmpty { swap(&payee, &notes) }
                let name = JavaScriptText.trim(payee)
                rows.append(TransactionCSVImportRow(
                    id: "camt-row-\(line)", sourceLine: line, dateText: day,
                    amountMinorUnits: cents, payeeName: name,
                    notes: settings.importNotes && !notes.isEmpty ? notes : nil,
                    categoryName: nil, cleared: settings.clearTransactions,
                    importedID: batch ? nil : entry.bankID, statementPayee: name.isEmpty ? nil : name
                ))
            }
            if batch, minorUnits(entry.amount, debit: debit).map({ Decimal($0) }) != total {
                throw TransactionCSVImportError.invalidRow(line: firstLine, reason: .ambiguousBookedAmount)
            }
        }
        // Actual's preview parses CAMT ISO days with a null date format.
        // Those comparisons tie, retaining the original statement order.
        try Task.checkCancellation()
        return rows
    }

    /// The indicator alone supplies the sign. A negative debit amount
    /// would otherwise be negated again and recorded as income.
    private static func minorUnits(_ raw: String?, debit: Bool) -> Int? {
        guard let raw else { return nil }
        let text = JavaScriptText.trim(raw)
        guard text.unicodeScalars.allSatisfy({ JavaScriptText.isDigit($0) || $0 == "." }),
              let amount = Double(text) else { return nil }
        let cents = ImportAmountParsing.amountToInteger(debit ? -amount : amount)
        guard abs(cents) <= ImportAmountParsing.maxSafeNumber else { return nil }
        return Int(exactly: cents)
    }
}
