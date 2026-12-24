"""A year of fictional household activity, in cents, ending in the showcase month."""

from __future__ import annotations

from collections import defaultdict
from dataclasses import dataclass


@dataclass(frozen=True)
class Month:
    first_pay: int
    second_pay: int
    freelance: int
    utilities: int
    investment: int
    market: int
    groceries: tuple[int, ...]
    dining: tuple[int, ...]
    fuel: tuple[int, ...]
    shopping: tuple[int, ...]
    extra: tuple[str, str, int, str] | None = None


# September through August in the fixture calendar. Larger December pay includes
# a bonus. The household cuts its contributions for repairs and a spring trip.
YEAR = (
    Month(441632, 449875, 41737, 16237, 255000, 115284,
          (9275, 6870, 11543, 7234), (1470, 8332, 2890), (5341, 4880), (4286, 7294)),
    Month(445320, 441632, 0, 13862, 230000, -168413,
          (7831, 12420, 10526), (2165, 9200, 3656, 1785), (4814, 5211, 3974), (8468,)),
    Month(441632, 453762, 67250, 17195, 265000, 264075,
          (10153, 8690, 7784, 15852, 4263), (3126, 5673, 8627), (5147, 4758), (6832, 5872, 3219, 3500)),
    Month(449906, 585632, 0, 21649, 305000, 49265,
          (8732, 7850, 17231, 12476), (3155, 8429, 1940, 5780, 9377),
          (5032, 4716, 5450), (3815, 8532), ("shopping", "store", 68740, "Holiday gifts")),
    Month(450000, 453782, 32500, 25883, 210000, -235883,
          (7746, 13155, 9448), (1897, 7683, 1730), (4530, 4876), (5137,),
          ("personal_care", "dentist", 48300, "Dental work")),
    Month(453658, 450000, 0, 23012, 220000, 201378,
          (7159, 9138, 6437, 8419), (2231, 6286, 7643, 1490), (4637, 4953, 3849), (13276, 2560)),
    Month(450000, 457692, 0, 19475, 120000, 67451,
          (11363, 6974, 8471), (1762, 9430, 3764), (5221, 4982), (7834,),
          ("transportation", "garage", 142689, "Brake and suspension repair")),
    Month(462483, 450000, 91500, 15983, 225000, 332158,
          (12170, 5430, 9863, 5627), (1563, 8430, 6042, 2500),
          (5640, 5284, 4955), (3843, 7987, 5234)),
    Month(450000, 452306, 0, 13063, 25000, -383716,
          (10725, 7051, 8926), (2372, 9360, 5761, 1320, 7626), (4832, 5093), (8612,),
          ("vacation", "outfitter", 442460, "Cabin and rail tickets")),
    Month(453483, 450000, 42750, 15746, 230000, 354299,
          (7482, 9253, 8031, 12674, 5930), (1623, 4980, 7331),
          (5543, 4850, 5219), (6732, 8340)),
    Month(450000, 463175, 0, 20936, 225000, -293564,
          (12632, 14807, 13448), (2791, 8365, 4803, 9685),
          (5132, 4797, 5270, 4863), (3480, 5250, 6358, 4000)),
    Month(450000, 450000, 0, 18400, 267500, 182465,
          (8400, 6750, 9200), (3400, 7800, 5200), (5200, 4800), (12900,)),
)


# Final month (assigned, available). History must fund this exact Budget screen.
SHOWCASE = {
    "auto": (200000, 0), "retirement": (267500, 0), "rent": (180000, 0),
    "groceries": (30000, 6550), "utilities": (18400, 0), "transportation": (20000, -8500),
    "insurance": (12000, 0), "dining": (25000, 15650), "entertainment": (15000, 27200),
    "subscriptions": (8000, 1500), "shopping": (25000, 11100), "personal_care": (8000, 12500),
    "emergency_fund": (75000, 1525000), "vacation": (30000, 90000),
}


def require(condition, message):
    if not condition:
        raise ValueError(message)


def validate_history(db, months):
    """Check the emitted ledger, including splits, at the same boundaries as Reports and Budget."""
    opening = dict(db.execute("SELECT acct, amount FROM transactions WHERE starting_balance_flag"))
    require(opening["invest"] == 6000000, "Expected a $60,000 Index Fund opening balance")
    invested = opening["invest"]
    savings = 0
    net = invested + opening["carloan"]
    require(len(months) == len(YEAR) == 12, "Expected a full year")
    worth = []
    changes = []
    losses = []
    payments = set()
    freelance = []
    spending = []
    trips = {}
    totals = defaultdict(set)
    extra_costs = db.execute("SELECT COUNT(*) FROM transactions WHERE id LIKE 'extra-%'").fetchone()[0]
    require(3 <= extra_costs <= 4, "Expected occasional large purchases")
    for month in months:
        rows = db.execute("""
            SELECT t.acct, t.description, t.category, t.amount, a.offbudget, c.is_income
            FROM transactions t JOIN accounts a ON a.id = t.acct
            LEFT JOIN categories c ON c.id = t.category
            WHERE NOT t.isParent AND t.date / 100 = ?
            """, (month,)).fetchall()

        def amounts(payee):
            return [value for _, merchant, _, value, _, _ in rows if merchant == payee]

        for payee, bill in (("landlord", 180000), ("insuranceco", 12000),
                            ("streamflix", 1500), ("telco", 6000)):
            require(amounts(payee) == [-bill], f"{month}: unexpected {payee} bill")
        require(len(amounts("employer")) == 2, f"{month}: expected two paychecks")
        totals["pay"].add(sum(amounts("employer")))
        totals["utilities"].add(sum(amounts("utilityco")))
        savings -= sum(amounts("xfer-savings"))
        interest, = [value for _, _, category, value, _, _ in rows if category == "interest"]
        require(interest == (savings + 125) // 250, f"{month}: interest does not match savings")
        savings += interest
        freelance.extend(amounts("freelanceclient"))
        payments.update(amounts("xfer-credit"))
        for category in ("groceries", "dining", "transportation", "shopping"):
            visits = [value for _, payee, kind, value, _, _ in rows
                      if kind == category and value < 0 and (kind != "transportation" or payee == "gasstation")]
            require(visits and len(visits) != trips.get(category), f"{month}: repeated trip count for {category}")
            trips[category] = len(visits)
            totals[category].add(sum(visits))

        market, = [value for acct, payee, _, value, _, _ in rows
                   if acct == "invest" and payee == "market-change"]
        contribution, = [value for acct, payee, _, value, _, _ in rows
                         if acct == "invest" and payee == "xfer-checking"]
        require(contribution > 0 and 0 < abs(market) * 20 <= invested, f"{month}: invalid fund activity")
        invested += contribution + market
        losses.append(market < 0)
        changes.append(sum(row[3] for row in rows))
        net += changes[-1]
        worth.append(net)
        spending.append(-sum(value for _, _, _, value, off, income in rows if not off and not income))

    require(all(len(values) == 12 for values in totals.values()), "Repeated pay, utilities or purchase totals")
    uncategorized = db.execute("""
        SELECT COUNT(*) FROM transactions t JOIN accounts a ON a.id = t.acct
        WHERE NOT a.offbudget AND NOT t.isParent AND t.category IS NULL AND t.transferred_id IS NULL
    """).fetchone()[0]
    require(uncategorized == 2, "Expected two uncategorized transactions")
    require(3 <= sum(losses) <= 4 and any(losses[-6:]), "Expected intermittent market losses")
    require(all(abs(a - b) * 10 > max(abs(a), abs(b)) for a, b in zip(changes, changes[1:])),
            "Adjacent net worth changes are too similar")
    for length in (6, 12):
        require(any(v < 0 for v in changes[1 - length:]) and 0 < worth[-length] < worth[-1] < 3 * worth[-length],
                f"Implausible {length}-month trend")
    require(2 <= len(set(freelance)) == len(freelance) < 12, "Expected occasional freelance income")
    require(len(payments) == 12, "Expected varying card payments")
    require(len(set(spending)) == 12 and abs(spending[-1] - spending[-2]) > 20000,
            "Spending comparison is too flat")
    for account, low, high in db.execute("""
        SELECT acct, MIN(balance), MAX(balance) FROM (
            SELECT acct, SUM(amount) OVER (PARTITION BY acct ORDER BY date) AS balance
            FROM transactions WHERE NOT isParent AND acct != 'carloan'
        ) GROUP BY acct
    """):
        require(-150000 < low and high <= 0 if account == "credit" else low >= 0,
                f"Unexpected {account} balance range: {low} to {high}")
    validate_envelopes(db, months)


def validate_envelopes(db, months):
    balances = defaultdict(int)
    funds = 0
    for month in months:
        # No negative carry except Vacation. Exclude uncategorized activity from
        # funds, since it has no matching envelope.
        assignments = dict(db.execute("SELECT category, amount FROM zero_budgets WHERE month=?", (month,)))
        for category in balances:
            if category != "vacation":
                balances[category] = max(0, balances[category])
        for category, amount in assignments.items():
            balances[category] += amount
        for category, value, income in db.execute("""
            SELECT t.category, SUM(t.amount), c.is_income FROM transactions t
            JOIN accounts a ON a.id = t.acct JOIN categories c ON c.id = t.category
            WHERE NOT a.offbudget AND NOT t.isParent AND t.date / 100 = ?
            GROUP BY t.category
        """, (month,)):
            funds += value
            if not income:
                balances[category] += value
        hold = db.execute("SELECT COALESCE(SUM(buffered),0) FROM zero_budget_months "
                          "WHERE replace(id, '-', '') = ?", (str(month),)).fetchone()[0]
        available = funds - sum(balances.values()) - hold
        require(available >= 0 and sum(v < 0 for v in balances.values()) <= 1, f"{month}: over budget")

    require(available == 96600 and hold == 45000, "Showcase To Budget or hold changed")
    require({key: (assignments[key], balance) for key, balance in balances.items()} == SHOWCASE,
            "Showcase assignments or available balances changed")
