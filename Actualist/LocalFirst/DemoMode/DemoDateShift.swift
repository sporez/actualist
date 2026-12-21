import Foundation
import GRDB

/// Only for a freshly extracted, synthetic archive. Its final calendar day is
/// fixture today, including the paid bill and its linked transaction.
struct DemoDateShift: Sendable {
    private let fixture: Int
    private let fixtureDays: Int
    private let today: Int
    private let months: Int
    private let days: Int

    init(fixtureMonth: String, today: String) throws {
        fixture = try BudgetTemplateCalendar.parseMonth(fixtureMonth)
        fixtureDays = try BudgetTemplateCalendar.daysInMonth(fixture)
        self.today = PackedDate.packed(fromISO: today)
        months = try BudgetTemplateCalendar.monthDistance(from: fixture, to: self.today / 100)
        guard let distance = ActualDateOnly.dayDistance(
            from: PackedDate.iso(fixture * 100 + fixtureDays), to: today
        ) else { throw LocalFirstError.invalidDownloadedBudget }
        days = distance
    }

    func apply(to url: URL) throws {
        guard days != 0 else { return }
        let queue = try DatabaseQueue(path: url.path)
        try queue.write { db in
            // A generated fixture has no sync history to replay over these cells.
            guard try Bool.fetchOne(db, sql: """
                SELECT NOT EXISTS (SELECT 1 FROM messages_crdt)
                   AND NOT EXISTS (SELECT 1 FROM messages_pending)
                """) == true else { throw LocalFirstError.invalidDownloadedBudget }
            for row in try Row.fetchAll(db, sql: "SELECT id, date FROM transactions") {
                let date: Int = row["date"]
                let shifted: Int
                if date / 100 == fixture {
                    // Preserve ties and both endpoints, even on the first of the month.
                    let day = 1 + (date % 100 - 1) * (today % 100 - 1) / (fixtureDays - 1)
                    shifted = today / 100 * 100 + day
                } else {
                    shifted = PackedDate.packed(fromISO: try moveDay(PackedDate.iso(date)))
                }
                let id: String = row["id"]
                try db.execute(sql: "UPDATE transactions SET date = ? WHERE id = ?", arguments: [shifted, id])
            }
            try moveBudgets(db)
            try moveSchedules(db)
        }
        try queue.close()
    }

    private func moveDay(_ day: String) throws -> String {
        guard let date = ActualDateOnly.date(from: day, timeZone: .gmt),
              let shifted = Calendar.actualScheduleGregorian.date(byAdding: .month, value: months, to: date)
        else { throw LocalFirstError.invalidDownloadedBudget }
        return ActualDateOnly.dayID(from: shifted, timeZone: .gmt)
    }

    private func moveBudgets(_ db: Database) throws {
        // Shift the leading edge first so overlapping windows never collide.
        let order = months > 0 ? "DESC" : "ASC"
        for table in [BudgetTable.envelope, .tracking] {
            let name = table.rawValue
            let rows = try Row.fetchAll(db, sql: "SELECT id, month, category FROM \(name) ORDER BY month \(order)")
            for row in rows {
                let oldID: String = row["id"]
                let month = try BudgetTemplateCalendar.shiftedMonth(row["month"], by: months)
                let id = BudgetRowSQL.budgetRowID(monthValue: month, categoryID: row["category"])
                try db.execute(sql: "UPDATE \(name) SET month = ?, id = ? WHERE id = ?", arguments: [month, id, oldID])
            }
        }
        for (table, key, prefix) in [("zero_budget_months", "id", ""), ("created_budgets", "month", ""),
                                     ("notes", "id", "budget-")] {
            let sql = "SELECT \(key) FROM \(table) WHERE \(key) LIKE ? ORDER BY \(key) \(order)"
            for id in try String.fetchAll(db, sql: sql, arguments: [prefix + "%"]) {
                let month = String(id.dropFirst(prefix.count))
                let newID = prefix + YearMonth.shiftedID(month, by: months)
                try db.execute(sql: "UPDATE \(table) SET \(key) = ? WHERE \(key) = ?", arguments: [newID, id])
            }
        }

        // The note-managed template is amount-only. Dated templates live in goal_def.
        for row in try Row.fetchAll(db, sql: """
            SELECT c.id, j.fullkey, j.key, j.value FROM categories c, json_tree(c.goal_def) j
            WHERE j.key IN ('starting', 'month', 'from') AND j.type = 'text'
            """) {
            let id: String = row["id"], path: String = row["fullkey"], key: String = row["key"]
            let value: String = row["value"]
            let shifted = key == "starting" ? try moveDay(value) : YearMonth.shiftedID(value, by: months)
            try db.execute(sql: "UPDATE categories SET goal_def = json_set(goal_def, ?, ?) WHERE id = ?",
                           arguments: [path, shifted, id])
        }
    }

    private func moveSchedules(_ db: Database) throws {
        // Both next-date cells and the rule start describe one occurrence in the fixture.
        let rows = try Row.fetchAll(db, sql: """
            SELECT n.id, n.base_next_date, r.id AS ruleID,
                   j.fullkey || CASE json_type(j.value, '$.value')
                       WHEN 'object' THEN '.value.start' ELSE '.value' END AS fullkey
            FROM schedules_next_date n JOIN schedules s ON s.id = n.schedule_id
            JOIN rules r ON s.rule = r.id, json_each(r.conditions) j
            WHERE json_extract(j.value, '$.field') = 'date'
            """)
        for row in rows {
            let oldDate: Int = row["base_next_date"]
            let id: String = row["id"], ruleID: String = row["ruleID"], path: String = row["fullkey"]
            guard let day = ActualDateOnly.shiftedDayID(PackedDate.iso(oldDate), byDays: days),
                  let epochDay = ActualDateOnly.epochDay(day) else { throw LocalFirstError.invalidDownloadedBudget }
            let date = PackedDate.packed(fromISO: day)
            let timestamp = epochDay * 86_400_000
            try db.execute(sql: """
                UPDATE schedules_next_date SET local_next_date = ?, base_next_date = ?,
                    local_next_date_ts = ?, base_next_date_ts = ? WHERE id = ?
                """, arguments: [date, date, timestamp, timestamp, id])
            try db.execute(sql: "UPDATE rules SET conditions = json_set(conditions, ?, ?) WHERE id = ?",
                           arguments: [path, day, ruleID])
        }
    }
}
