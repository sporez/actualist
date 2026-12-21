#!/usr/bin/env python3
"""
Generate the bundled Actualist demo budget artifact.

Output: a zip containing a single `db.sqlite`, committed at
`Actualist/Resources/DemoBudget.zip`. Typing `demo` in the onboarding server
URL field installs this budget and enters a fully local demo mode that never
contacts a server.

From the repository root, run:
  python3 scripts/generate-demo-budget/generate_demo_budget.py

The default regenerates both bundled demos and updates DemoBudget.swift.
Use --output with another path for a standalone envelope fixture. Only the
Python standard library and the checked-in New Budget inputs are required.

Use fictional households only. Keep the original seven months' transaction IDs
stable. The last day of DemoBudget.fixtureMonth is fixture today. The app
shifts only the newly extracted copy when installing either demo.

  - UI-managed examples for every template family: Fixed cadence, Balance Limit,
    Refill, Save by Date, Percentage, Copy, Average, Schedule, Remainder, and
    Goal. Rent also carries a multiline automation Note.
  - One note-managed template (Groceries) and one genuinely empty category
    (Retirement) so Edit, View, and Add doors are visible.
"""

from __future__ import annotations

import argparse
import calendar
import datetime
import hashlib
import json
import re
import sqlite3
import subprocess
import sys
import tempfile
import zipfile
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]
BUNDLE = ROOT / "Actualist/Resources/DemoBudget.zip"
DEMO_SWIFT = ROOT / "Actualist/LocalFirst/DemoMode/DemoBudget.swift"


def create_schema(cur: sqlite3.Cursor) -> None:
    # parity/new-budget-schema/emit_swift.py emits verbatim SQL in a raw
    # literal and rejects backslashes and embedded triple quotes.
    source = (ROOT / "Actualist/LocalFirst/Database/ActualStarterSchema.swift").read_text()
    ddl = re.findall(r'^    static let sql = #"""\n(.+?)\n"""#$', source, re.M | re.S)
    if len(ddl) != 1 or "\\" in ddl[0]:
        raise SystemExit("Expected one unescaped ActualStarterSchema.sql literal")
    cur.executescript(ddl[0])

    # NewBudgetStarterSchemaTests checks this list against PortableBudgetSchema.
    # Like NewBudgetSeedSQL, leave messages_clock empty until the first open.
    pin = json.loads((ROOT / "config/parity/oracle-pin.json").read_text())
    migrations = ROOT / pin["fixtureDirectory"] / "NewBudget/migrations.txt"
    ids = [int(line) for line in migrations.read_text().splitlines()]
    if not ids:
        raise SystemExit("Missing New Budget migrations")
    cur.executemany("INSERT INTO __migrations__ (id) VALUES (?)", [(i,) for i in sorted(ids)])


# --- Static reference data --------------------------------------------------

ACCOUNTS = [
    # id, name, offbudget, closed, sort_order
    ("checking", "Everyday Checking", 0, 0, 1),
    ("savings", "High-Yield Savings", 0, 0, 2),
    ("credit", "Harbor Credit Card", 0, 0, 3),
    ("cash", "Pocket Cash", 0, 0, 4),
    ("invest", "Index Fund", 1, 0, 5),
    ("carloan", "Car Loan", 1, 1, 6),  # off-budget, closed
]

GROUPS = [
    # id, name, is_income, sort_order
    ("essentials", "Essentials", 0, 1),
    ("lifestyle", "Lifestyle", 0, 2),
    ("savings", "Savings Goals", 0, 3),
    ("income", "Income", 1, 4),
    ("past", "Past Projects", 0, 5),
]

CATEGORIES = [
    # id, name, group, is_income, sort_order
    ("rent", "Rent", "essentials", 0, 1),
    ("groceries", "Groceries", "essentials", 0, 2),
    ("utilities", "Utilities", "essentials", 0, 3),
    ("transportation", "Transportation", "essentials", 0, 4),
    ("insurance", "Insurance", "essentials", 0, 5),
    ("dining", "Dining", "lifestyle", 0, 1),
    ("entertainment", "Entertainment", "lifestyle", 0, 2),
    ("subscriptions", "Subscriptions", "lifestyle", 0, 3),
    ("shopping", "Shopping", "lifestyle", 0, 4),
    ("personal_care", "Personal Care", "lifestyle", 0, 5),
    ("emergency_fund", "Emergency Fund", "savings", 0, 1),
    ("vacation", "Vacation", "savings", 0, 2),
    ("retirement", "Retirement", "savings", 0, 3),
    ("auto", "Car Payments", "essentials", 0, 6),
    ("gym", "Gym", "lifestyle", 0, 6),
    ("move", "Moving Day", "past", 0, 1),
    ("paycheck", "Paycheck", "income", 1, 1),
    ("freelance", "Freelance", "income", 1, 2),
    ("interest", "Interest", "income", 1, 3),
]

PAYEES = [
    # id, name, category, transfer_acct
    ("landlord", "Landlord Co", "rent", None),
    ("grocer", "Fresh Market", "groceries", None),
    ("utilityco", "City Utilities", "utilities", None),
    ("gasstation", "QuickFuel", "transportation", None),
    ("insuranceco", "SafeCover", "insurance", None),
    ("cafe", "Daily Grind", "dining", None),
    ("restaurant", "Bistro Nove", "dining", None),
    ("streamflix", "StreamFlix", "subscriptions", None),
    ("telco", "MobileCo", "subscriptions", None),
    ("employer", "Payroll Inc", "paycheck", None),
    ("freelanceclient", "Pixel Studio", "freelance", None),
    ("store", "MarketPlace", "shopping", None),
    ("salon", "Glow Studio", "personal_care", None),
    ("outfitter", "Pinecone Outpost", "shopping", None),
    ("club", "Sparrow Swim Club", "entertainment", None),
    ("farm", "Meadowbox Produce", "groceries", None),
    ("xfer-cash", "", None, "cash"),
    ("xfer-invest", "", None, "invest"),
    ("xfer-checking", "", None, "checking"),
    ("xfer-savings", "", None, "savings"),
    ("xfer-credit", "", None, "credit"),
    ("xfer-carloan", "", None, "carloan"),
]


def month_int(year: int, month: int) -> int:
    return year * 100 + month


def date_int(year: int, month: int, day: int) -> int:
    return year * 10000 + month * 100 + day


def month_window(end_date: datetime.date, months_back: int):
    """Return list of (year, month) from months_back before end_date's month
    through end_date's month."""
    y, m = end_date.year, end_date.month
    for _ in range(months_back):
        m -= 1
        if m < 1:
            m = 12
            y -= 1
    months = []
    while (y, m) <= (end_date.year, end_date.month):
        months.append((y, m))
        m += 1
        if m > 12:
            m = 1
            y += 1
    return months


def build_transactions(months, *, history=False):
    """Return rows of (id, acct, date, amount, category, payee, cleared,
    transferred_id, notes)."""
    txns = []
    counter = 0
    namespace = "history-" if history else ""

    def next_id(prefix: str) -> str:
        nonlocal counter
        counter += 1
        return f"{namespace}{prefix}-{counter:05d}"

    def add_transfer(from_acct: str, to_acct: str, day: int, amount: int,
                     year: int, month: int):
        from_id = next_id("xfer")
        to_id = next_id("xfer")
        date = date_int(year, month, day)
        txns.append((from_id, from_acct, date, -amount, None,
                     f"xfer-{to_acct}", 1, to_id, None))
        txns.append((to_id, to_acct, date, amount, None,
                     f"xfer-{from_acct}", 1, from_id, None))

    for (year, month) in months:
        # Paycheck on the 1st and 15th -> checking, income.
        for day in (1, 15):
            txns.append((next_id("pay"), "checking", date_int(year, month, day),
                         450000, "paycheck", "employer", 1, None, None))
        # Rent on the 2nd -> checking, rent.
        txns.append((next_id("rent"), "checking", date_int(year, month, 2),
                     -180000, "rent", "landlord", 1, None, None))
        # Groceries: a few trips.
        for day, amt in ((5, -8400), (12, -6750), (22, -9200)):
            txns.append((next_id("groc"), "checking", date_int(year, month, day),
                         amt, "groceries", "grocer", 1, None, None))
        # Utilities mid-month.
        txns.append((next_id("util"), "checking", date_int(year, month, 18),
                     -18400, "utilities", "utilityco", 1, None, None))
        # Gas/transportation.
        for day, amt in ((8, -5200), (20, -4800)):
            txns.append((next_id("gas"), "checking", date_int(year, month, day),
                         amt, "transportation", "gasstation", 1, None, None))
        # Insurance monthly.
        txns.append((next_id("ins"), "checking", date_int(year, month, 10),
                     -12000, "insurance", "insuranceco", 1, None, None))
        # Dining.
        for day, amt, payee in ((6, -3400, "cafe"), (14, -7800, "restaurant"),
                               (27, -5200, "restaurant")):
            txns.append((next_id("din"), "checking", date_int(year, month, day),
                         amt, "dining", payee, 0, None, None))
        # Subscriptions on the credit card.
        txns.append((next_id("sub1"), "credit", date_int(year, month, 3),
                     -1500, "subscriptions", "streamflix", 1, None, None))
        txns.append((next_id("sub2"), "credit", date_int(year, month, 7),
                     -6000, "subscriptions", "telco", 1, None, None))
        # Entertainment + shopping + personal care on the credit card.
        txns.append((next_id("ent"), "credit", date_int(year, month, 9),
                     -4200, "entertainment", "store", 0, None, None))
        txns.append((next_id("shop"), "credit", date_int(year, month, 16),
                     -12900, "shopping", "store", 0, None, None))
        txns.append((next_id("care"), "credit", date_int(year, month, 23),
                     -6500, "personal_care", "salon", 0, None, None))
        # Interest income to savings.
        txns.append((next_id("int"), "savings", date_int(year, month, 28),
                     3200, "interest", None, 1, None, None))

        # Completed transfers.
        add_transfer("checking", "savings", 20, 50000, year, month)
        add_transfer("checking", "credit", 25, 30000, year, month)

    if history:
        return txns

    # One purchase still needs review.
    ly, lm = months[-1]
    txns.append((next_id("uncat"), "checking", date_int(ly, lm, 19),
                 -7300, None, "grocer", 0, None, "Needs a category"))

    return txns


def build_budget_assignments(months):
    """Return [(month_int, category, amount, carryover)] for the last 3 months,
    tuned for green/yellow/red Budget states."""
    last_three = months[-3:]
    assignments = []
    for idx, (year, month) in enumerate(last_three):
        m = month_int(year, month)
        if idx == 0:
            # Two months ago: overspent groceries (red), under others (green).
            assignments.append((m, "rent", 180000, 0))
            assignments.append((m, "groceries", 18000, 0))      # spent ~24350 -> red
            assignments.append((m, "utilities", 18400, 0))
            assignments.append((m, "transportation", 20000, 0))
            assignments.append((m, "insurance", 12000, 0))
            assignments.append((m, "dining", 30000, 0))         # spent ~16400 -> green
            assignments.append((m, "entertainment", 15000, 0))
            assignments.append((m, "subscriptions", 8000, 0))
            assignments.append((m, "shopping", 25000, 0))
            assignments.append((m, "personal_care", 12000, 0))
            assignments.append((m, "emergency_fund", 50000, 0))
            assignments.append((m, "vacation", 30000, 0))
        elif idx == 1:
            # Last month: dining near zero, shopping overspent (red).
            assignments.append((m, "rent", 180000, 0))
            assignments.append((m, "groceries", 30000, 0))      # spent ~24350 -> green
            assignments.append((m, "utilities", 18400, 0))
            assignments.append((m, "transportation", 20000, 0))
            assignments.append((m, "insurance", 12000, 0))
            assignments.append((m, "dining", 16000, 0))        # spent ~16400 -> ~zero
            assignments.append((m, "entertainment", 15000, 0))
            assignments.append((m, "subscriptions", 8000, 0))
            assignments.append((m, "shopping", 9000, 0))       # spent ~12900 -> red
            assignments.append((m, "personal_care", 12000, 0))
            assignments.append((m, "emergency_fund", 50000, 0))
            assignments.append((m, "vacation", 30000, 0))
        else:
            # This month: partial assignment, plenty of green available.
            assignments.append((m, "rent", 180000, 0))
            assignments.append((m, "groceries", 30000, 0))
            assignments.append((m, "utilities", 18400, 0))
            assignments.append((m, "transportation", 20000, 0))
            assignments.append((m, "insurance", 12000, 0))
            assignments.append((m, "dining", 25000, 0))
            assignments.append((m, "entertainment", 15000, 0))
            assignments.append((m, "subscriptions", 8000, 0))
            assignments.append((m, "shopping", 25000, 0))
            assignments.append((m, "personal_care", 8000, 0))
            assignments.append((m, "emergency_fund", 75000, 0))
            assignments.append((m, "vacation", 30000, 0))
    return assignments


def add_household_activity(cur, months, today):
    def row(key, account, day, amount, payee, category=None, notes=None, *,
            peer=None, parent=None, split=False, order=0, opening=False):
        cur.execute(
            "INSERT INTO transactions (id, acct, date, amount, description, category, notes, "
            "transferred_id, parent_id, isParent, isChild, sort_order, starting_balance_flag) "
            "VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)",
            (key, account, day, amount, payee, category, notes, peer, parent,
             split, parent is not None, order, opening),
        )

    row("opening-credit", "credit", date_int(*months[0], 1), -32000, None, opening=True)
    for index, period in enumerate(months):
        month = month_int(*period)
        # Extra principal and investment contributions leave room for the next paycheck.
        for account, category, amount, day in [
            ("carloan", "auto", 200000, 17), ("invest", "retirement", 240000 + index * 2500, 21)
        ]:
            key = f"{account}-{index + 1}"
            date = date_int(*period, day)
            row(key, "checking", date, -amount, f"xfer-{account}", category, peer=key + "-in")
            row(key + "-in", account, date, amount, "xfer-checking", peer=key)
            cur.execute("INSERT INTO zero_budgets (id, month, category, amount) VALUES (?, ?, ?, ?)",
                        (f"{month}-{category}", month, category, amount))
        if index < len(months) - 3:
            # Build a household emergency reserve over the first nine months.
            cur.execute("INSERT INTO zero_budgets (id, month, category, amount) VALUES (?, ?, ?, ?)",
                        (f"{month}-emergency_fund", month, "emergency_fund", 150000))
            # Assign the historical expenses as spent. Preserve the hand-tuned final quarter.
            cur.execute("""
                INSERT INTO zero_budgets (id, month, category, amount)
                SELECT ? || '-' || category, ?, category, -SUM(amount)
                FROM transactions WHERE date / 100 = ? AND amount < 0 AND category IS NOT NULL
                    AND category NOT IN ('auto', 'retirement') AND starting_balance_flag = 0
                GROUP BY category ORDER BY category
                """, (month, month, month))

    def on(day):
        return date_int(*months[-1], day)

    row("camp", "checking", on(26), -16800, "outfitter", notes="Lake weekend #camp", split=True)
    row("camp-gear", "checking", on(26), -11600, "outfitter", "shopping",
        "Sleeping bags #camp", parent="camp", order=2)
    row("camp-pass", "checking", on(26), -5200, "outfitter", "entertainment",
        "Trail passes #camp", parent="camp", order=1)
    row("market", "checking", on(24), -10750, "grocer", notes="Cash back #pantry", split=True)
    row("market-food", "checking", on(24), -4750, "grocer", "groceries", parent="market", order=2)
    row("market-cash", "checking", on(24), -6000, "xfer-cash", peer="cash-in", parent="market", order=1)
    row("cash-in", "cash", on(24), 6000, "xfer-checking", peer="market-cash")
    row("snacks", "cash", on(25), -950, "cafe", "dining", "Picnic #camp")
    row("return", "credit", on(23), 2400, "store", "shopping", "Returned a lamp #home")
    row("supper", "checking", on(22), -5200, "restaurant", "dining", "Family supper")
    row("service", "checking", on(16), -38500, "store", "transportation", "New tires #car")

    cur.execute("UPDATE transactions SET schedule = 'power', date = ? WHERE date = ? AND description = 'utilityco'",
                (on(today.day), on(18)))
    cur.execute("UPDATE transactions SET cleared = 1, reconciled = 1 WHERE date <= ?", (on(22),))
    cur.execute("UPDATE transactions SET cleared = 0, reconciled = 0 WHERE category IS NULL "
                "AND notes = 'Needs a category'")


def add_schedules(cur, today):
    def add(key, name, days, amount, frequency=None, payee=None, completed=False):
        date = today + datetime.timedelta(days=days)
        value = date.isoformat()
        if frequency:
            value = {"start": value, "frequency": frequency, "interval": 1}
        conditions = [{"field": "amount", "op": "is", "value": amount},
                      {"field": "date", "op": "is", "value": value}]
        if payee:
            conditions.extend([{"field": "acct", "op": "is", "value": "checking"},
                               {"field": "description", "op": "is", "value": payee}])
        rule = key + "-rule"
        cur.execute("INSERT INTO rules (id, conditions, actions) VALUES (?, ?, ?)",
                    (rule, json.dumps(conditions), json.dumps([{"op": "link-schedule", "value": key}])))
        cur.execute("INSERT INTO schedules (id, name, rule, completed) VALUES (?, ?, ?, ?)",
                    (key, name, rule, completed))
        packed = date_int(date.year, date.month, date.day)
        timestamp = (date - datetime.date(1970, 1, 1)).days * 86400000
        cur.execute("INSERT INTO schedules_next_date (id, schedule_id, local_next_date, "
                    "local_next_date_ts, base_next_date, base_next_date_ts) VALUES (?, ?, ?, ?, ?, ?)",
                    (key + "-next", key, packed, timestamp, packed, timestamp))

    # Keep the annual template's account-free reminder for the dense fallback rows in SchedulesUITests.
    add("annual-insurance", "Annual Insurance", 25, -120000, "yearly")
    add("power", "Electric Bill", 0, -18400, "monthly", "utilityco")
    add("camp-deposit", "Campsite Deposit", -10, -5000, payee="outfitter", completed=True)
    add("lessons", "Swim Lessons", -3, -6500, "monthly", "club")
    add("produce", "Produce Box", 0, -3200, "weekly", "farm")
    add("bonus", "Year End Bonus", 3, 75000, payee="employer")


def add_rules_and_filters(cur):
    # Imported descriptions are deliberately absent from the manual ledger.
    def rule(key, stage, conditions, actions):
        cur.execute("INSERT INTO rules (id, stage, conditions, actions) VALUES (?, ?, ?, ?)",
                    (key, stage, json.dumps(conditions), json.dumps(actions)))

    rule("identify-farm", "pre",
         [{"field": "imported_description", "op": "contains", "value": "MEADOWBOX"}],
         [{"op": "set", "field": "description", "value": "farm"}])
    rule("club-fees", None,
         [{"field": "description", "op": "is", "value": "club"},
          {"field": "amount", "op": "lt", "value": 0}],
         [{"op": "set", "field": "category", "value": "entertainment"}])
    rule("tag-outings", "post",
         [{"field": "notes", "op": "contains", "value": "trail rental"},
          {"field": "notes", "op": "doesNotContain", "value": "#camp"}],
         [{"op": "append-notes", "value": " #camp"}])
    actions = []
    for index, method, amount, category in [(1, "fixed-percent", 80, "groceries"), (2, "remainder", 0, "shopping")]:
        actions.extend([
            {"op": "set-split-amount", "type": "number", "value": amount,
             "options": {"splitIndex": index, "method": method}},
            {"op": "set", "field": "category", "value": category, "options": {"splitIndex": index}},
        ])
    rule("market-basket", None,
         [{"field": "imported_description", "op": "is", "value": "PANTRY AND HOME"}], actions)
    for key, name, conditions in [
        ("food", "Food and Dining", [{"field": "category", "op": "oneOf",
                                      "type": "id", "value": ["groceries", "dining"]}]),
        ("large", "Large Purchases", [{"field": "amount", "op": "lt", "type": "number", "value": -10000}]),
    ]:
        cur.execute("INSERT INTO transaction_filters (id, name, conditions) VALUES (?, ?, ?)",
                    (key, name, json.dumps(conditions)))


def populate(conn: sqlite3.Connection, end_date: datetime.date):
    cur = conn.cursor()
    create_schema(cur)

    cur.executemany(
        "INSERT INTO accounts (id, name, offbudget, closed, sort_order) VALUES (?, ?, ?, ?, ?)",
        ACCOUNTS,
    )
    cur.executemany(
        "INSERT INTO category_groups (id, name, is_income, sort_order) VALUES (?, ?, ?, ?)",
        GROUPS,
    )
    cur.executemany(
        "INSERT INTO categories (id, name, cat_group, is_income, sort_order, template_settings) "
        "VALUES (?, ?, ?, ?, ?, NULL)",
        CATEGORIES,
    )
    cur.executemany(
        "INSERT INTO payees (id, name, category, transfer_acct) VALUES (?, ?, ?, ?)",
        PAYEES,
    )
    cur.executemany(
        "INSERT INTO payee_mapping (id, targetId) VALUES (?, ?)",
        [(p[0], p[0]) for p in PAYEES],
    )
    cur.executemany(
        "INSERT INTO category_mapping (id, transferId) VALUES (?, ?)",
        [(c[0], c[0]) for c in CATEGORIES],
    )

    cur.executemany("INSERT INTO account_groups (id, name, sort_order) VALUES (?, ?, ?)",
                    [("daily", "Daily Spending", 1), ("reserves", "Reserves", 2)])
    cur.execute("UPDATE accounts SET account_group_id = 'daily' WHERE id IN ('checking','cash','credit')")
    cur.execute("UPDATE accounts SET account_group_id = 'reserves' WHERE id = 'savings'")
    cur.execute("UPDATE category_groups SET hidden = 1 WHERE id = 'past'")
    cur.execute("UPDATE categories SET hidden = 1 WHERE id = 'gym'")

    add_schedules(cur, end_date)
    add_rules_and_filters(cur)
    # The report calendar reads the first calendar card's transfer setting.
    cur.execute("INSERT INTO dashboard_pages (id, name, sort_order) VALUES ('main', 'Main', 1)")
    cur.execute(
        "INSERT INTO dashboard (id, type, width, height, x, y, meta, dashboard_page_id) "
        "VALUES ('calendar', 'calendar-card', 8, 4, 0, 0, ?, 'main')",
        (json.dumps({"name": "Transaction Calendar", "conditions": [
            {"field": "transfer", "op": "is", "value": False}]}),),
    )

    month_note_id = f"budget-{end_date.year:04d}-{end_date.month:02d}"
    cur.executemany(
        "INSERT INTO notes (id, note) VALUES (?, ?)",
        [
            # Groceries is the view-only note-managed example. Do not also put a
            # UI template on this category.
            ("groceries", "Plan pantry-first meals before shopping.\n#template 350"),
            ("essentials", "Review recurring household costs each quarter."),
            ("account-checking", "Primary account for everyday spending."),
            (month_note_id, "Keep this month focused on the vacation goal."),
        ],
    )

    # Starting debt is paid down over the following twelve months.
    # Car Loan: off-budget negative balance (a debt), recorded ~1 year ago.
    cur.execute(
        "INSERT INTO transactions (id, acct, date, amount, category, tombstone, "
        "isParent, starting_balance_flag, cleared, sort_order) "
        "VALUES ('opening-carloan', 'carloan', ?, -2400000, NULL, 0, 0, "
        "1, 1, 0)",
        (date_int(end_date.year - 1, end_date.month, 1),),
    )

    months = month_window(end_date, months_back=11)
    txns = build_transactions(months[:-7], history=True) + build_transactions(months[-7:])
    cur.executemany(
        "INSERT INTO transactions (id, acct, date, amount, category, tombstone, "
        "isParent, description, cleared, transferred_id, notes) "
        "VALUES (?, ?, ?, ?, ?, 0, 0, ?, ?, ?, ?)",
        [(t[0], t[1], t[2], t[3], t[4], t[5], t[6], t[7], t[8]) for t in txns],
    )

    add_household_activity(cur, months, end_date)
    assignments = build_budget_assignments(months)
    cur.executemany(
        "INSERT INTO zero_budgets (id, month, category, amount, carryover) VALUES (?, ?, ?, ?, ?)",
        [(f"{month}-{category}", month, category, amount, carryover)
         for month, category, amount, carryover in assignments],
    )
    current = month_int(*months[-1])
    cur.execute("INSERT INTO zero_budget_months (id, buffered) VALUES (?, ?)",
                (end_date.strftime("%Y-%m"), 45000))
    cur.execute("UPDATE zero_budgets SET carryover = 1 WHERE category = 'vacation'")
    cur.executemany("UPDATE zero_budgets SET goal = ?, long_goal = ? WHERE category = ? AND month = ?",
                    [(35000, 0, "groceries", current), (150000, 1, "vacation", current)])
    apply_templates(cur, end_date)

    conn.commit()


def apply_templates(cur: sqlite3.Cursor, end_date: datetime.date) -> None:
    """Populate a complete fictional catalog for editor and door smoke tests."""
    starting = f"{end_date.year:04d}-{end_date.month:02d}-01"
    def definition(entries):
        return json.dumps(entries, separators=(",", ":"))

    rent_goal_def = definition([
        {
            "amount": 1800,
            "description": "Set aside before weekend plans.\nReview after payday.",
            "directive": "template",
            "period": {"amount": 1, "period": "month"},
            "priority": 1,
            "starting": starting,
            "type": "periodic",
        },
        {
            "directive": "template",
            "priority": None,
            "type": "remainder",
            "weight": 1,
        },
    ])
    utilities_goal_def = definition([
        {
            "amount": 40,
            "description": "Weekly utility buffer.",
            "directive": "template",
            "period": {"amount": 1, "period": "week"},
            "priority": 1,
            "starting": starting,
            "type": "periodic",
        }
    ])
    transportation_goal_def = definition([
        {
            "amount": 80,
            "directive": "template",
            "period": {"amount": 1, "period": "month"},
            "priority": 1,
            "starting": starting,
            "type": "periodic",
        },
        {
            "amount": 250,
            "description": "Keep a monthly travel cushion.",
            "directive": "template",
            "hold": True,
            "period": "monthly",
            "priority": None,
            "type": "limit",
        }
    ])
    insurance_goal_def = definition([
        {
            "amount": 120,
            "directive": "template",
            "period": {"amount": 1, "period": "month"},
            "priority": 1,
            "starting": starting,
            "type": "periodic",
        },
        {
            "amount": 240,
            "description": "Keep the insurance reserve topped up.",
            "directive": "template",
            "hold": True,
            "period": "monthly",
            "priority": None,
            "type": "limit",
        },
        {
            "description": "Refill the reserve automatically.",
            "directive": "template",
            "priority": 2,
            "type": "refill",
        },
    ])
    dining_goal_def = definition([
        {
            "amount": 900,
            "annual": False,
            "description": "Save for the next dinner celebration.",
            "directive": "template",
            "month": "2026-12",
            "priority": 1,
            "repeat": 1,
            "type": "by",
        }
    ])
    entertainment_goal_def = definition([
        {
            "amount": 1200,
            "annual": False,
            "description": "Spend this on a winter getaway.",
            "directive": "template",
            "from": "2026-09",
            "month": "2026-11",
            "priority": 1,
            "repeat": 1,
            "type": "spend",
        }
    ])
    subscriptions_goal_def = definition([
        {
            "category": "all income",
            "description": "Use a small share of income for subscriptions.",
            "directive": "template",
            "percent": 5,
            "previous": False,
            "priority": 1,
            "type": "percentage",
        }
    ])
    shopping_goal_def = definition([
        {
            "description": "Match the recent shopping month.",
            "directive": "template",
            "lookBack": 2,
            "priority": 1,
            "type": "copy",
        }
    ])
    personal_care_goal_def = definition([
        {
            "adjustment": -10,
            "adjustmentType": "percent",
            "description": "Trim the average by ten percent.",
            "directive": "template",
            "numMonths": 3,
            "priority": 1,
            "type": "average",
        }
    ])
    emergency_fund_goal_def = definition([
        {
            "adjustment": 50,
            "adjustmentType": "fixed",
            "description": "Cover the full annual bill when due.",
            "directive": "template",
            "full": True,
            "name": "Annual Insurance",
            "priority": 1,
            "scheduleId": "annual-insurance",
            "type": "schedule",
        }
    ])
    vacation_goal_def = definition([
        {
            "amount": 1500,
            "description": "A simple demo savings goal.",
            "directive": "goal",
            "priority": None,
            "type": "goal",
        }
    ])
    groceries_goal_def = json.dumps(
        [
            {
                "directive": "template",
                "monthly": 350,
                "priority": 0,
                "type": "simple",
            }
        ],
        separators=(",", ":"),
    )
    for category_id, goal_def in {
        "rent": rent_goal_def,
        "utilities": utilities_goal_def,
        "transportation": transportation_goal_def,
        "insurance": insurance_goal_def,
        "dining": dining_goal_def,
        "entertainment": entertainment_goal_def,
        "subscriptions": subscriptions_goal_def,
        "shopping": shopping_goal_def,
        "personal_care": personal_care_goal_def,
        "emergency_fund": emergency_fund_goal_def,
        "vacation": vacation_goal_def,
    }.items():
        cur.execute(
            "UPDATE categories SET goal_def = ?, template_settings = ? WHERE id = ?",
            (goal_def, '{"source":"ui"}', category_id),
        )
    cur.execute(
        "UPDATE categories SET goal_def = ?, template_settings = ? WHERE id = 'groceries'",
        (groceries_goal_def, '{"source":"notes"}'),
    )


def build_archive(out_path: Path, db_path: Path, end_date: datetime.date) -> None:
    conn = sqlite3.connect(str(db_path))
    try:
        populate(conn, end_date)
        rows = conn.execute("PRAGMA integrity_check").fetchall()
        if rows != [("ok",)]:
            raise SystemExit(f"integrity_check failed: {rows}")
        row_counts = {
            "accounts": conn.execute("SELECT COUNT(*) FROM accounts").fetchone()[0],
            "category_groups": conn.execute("SELECT COUNT(*) FROM category_groups").fetchone()[0],
            "categories": conn.execute("SELECT COUNT(*) FROM categories").fetchone()[0],
            "transactions": conn.execute("SELECT COUNT(*) FROM transactions").fetchone()[0],
            "zero_budgets": conn.execute("SELECT COUNT(*) FROM zero_budgets").fetchone()[0],
            "payees": conn.execute("SELECT COUNT(*) FROM payees").fetchone()[0],
            "notes": conn.execute("SELECT COUNT(*) FROM notes").fetchone()[0],
        }
    finally:
        conn.close()

    # Do not inherit db.sqlite's filesystem mtime into the archive. A stable
    # entry header keeps the committed digest reproducible across regenerations.
    archive_info = zipfile.ZipInfo("db.sqlite", date_time=(2020, 1, 1, 0, 0, 0))
    archive_info.compress_type = zipfile.ZIP_DEFLATED
    archive_info.create_system = 3
    archive_info.external_attr = 0o600 << 16
    with zipfile.ZipFile(
        out_path,
        "w",
        compression=zipfile.ZIP_DEFLATED,
        compresslevel=9,
    ) as archive:
        archive.writestr(
            archive_info,
            db_path.read_bytes(),
            compress_type=zipfile.ZIP_DEFLATED,
            compresslevel=9,
        )
    for name, count in row_counts.items():
        print(f"  {name}: {count}")


def swift_field(source: str, name: str, pattern: str) -> re.Match:
    values = list(re.finditer(rf'^    (?:public )?static let {name} =\s*{pattern}$', source, re.M))
    if len(values) != 1:
        raise SystemExit(f"Expected one DemoBudget.{name} declaration")
    return values[0]


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", type=Path, default=BUNDLE,
                        help="Use a different path to generate only a standalone envelope zip.")
    parser.add_argument("--end-date", type=datetime.date.fromisoformat,
                        help="Last month as YYYY-MM-DD (default: DemoBudget.fixtureMonth).")
    args = parser.parse_args()
    out_path = args.output.resolve()
    source = DEMO_SWIFT.read_text()
    month = swift_field(source, "fixtureMonth", r'"([0-9]{4}-[0-9]{2})"').group(1)
    end_date = args.end_date or datetime.date.fromisoformat(month + "-01")
    if out_path == BUNDLE and end_date.strftime("%Y-%m") != month:
        parser.error("Use a separate --output for a different fixture month")

    # A paid occurrence on the last fixture day stays on today even on the 1st.
    end_date = end_date.replace(day=calendar.monthrange(end_date.year, end_date.month)[1])
    with tempfile.TemporaryDirectory() as directory:
        archive = Path(directory) / "demo.zip"
        build_archive(archive, Path(directory) / "db.sqlite", end_date)
        data = archive.read_bytes()
    sha = hashlib.sha256(data).hexdigest()
    if out_path == BUNDLE:
        version = swift_field(source, "fileID", r'"actualist-demo-budget-v([0-9]+)"')
        digest = swift_field(source, "artifactSHA256", r'"([0-9a-f]{64})"')
        count = swift_field(source, "artifactByteCount", r'([0-9]+)')
        updates = {digest: sha, count: str(len(data))}
        if digest.group(1) != sha:
            updates[version] = str(int(version.group(1)) + 1)
        # Replace only the captured values, from the end so offsets stay valid.
        for field in sorted(updates, key=lambda m: m.start(), reverse=True):
            source = source[:field.start(1)] + updates[field] + source[field.end(1):]

    out_path.parent.mkdir(parents=True, exist_ok=True)
    out_path.write_bytes(data)
    print(f"{out_path.name}: {len(data)} bytes; SHA-256 {sha}", flush=True)
    if out_path == BUNDLE:
        DEMO_SWIFT.write_text(source)
        subprocess.run([sys.executable, Path(__file__).with_name("generate_tracking_demo.py")], check=True)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
