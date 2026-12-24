#!/usr/bin/env python3
"""Makes the benchmark inputs: one JSON file per dataset and size, read by both sides.

    generate.py DIR [--sizes 1000,10000,100000] [--accounts 10,100,1000]

The same arguments always write the same bytes: every random choice comes from a fixed seed and
nothing reads the clock. Dates are day numbers from 1970-01-01 and amounts are decimal text with
at most four places, the scale of the Rails columns, so neither side rounds on the way in.

Datasets, where N is the size:
  cash      one Depository account with N transactions, a tenth in EUR with a rate for every day,
            an opening and a current anchor and a reconciliation every 90 days
  invest    one Investment account: securities with a price every weekday and N / 20 trades
  book      a family with N transactions in 4 accounts, 40 categories and 20 merchants, and a budget
  transfer  N transactions of 4 accounts, of which N / 10 are the two sides of N / 20 transfers
  csv       a transaction file of N rows (its text is a field of the JSON)
  sheet     a family with that many accounts of all nine types in three currencies
"""
import argparse, json, os, random

TODAY = 20_619  # 2026-06-15
DAYS = {1_000: 365, 10_000: 1_825, 100_000: 3_650}
SECURITIES = {1_000: 5, 10_000: 10, 100_000: 10}
KINDS = ["Depository", "Investment", "Crypto", "Property", "Vehicle", "OtherAsset", "CreditCard", "Loan", "OtherLiability"]
NAMES = ["Coffee shop", "Rent March", "Groceries at the corner", "Bus ticket", "Pharmacy", "Card purchase at store number 1", "Book store", "Electric bill", "Lunch", "Cinema"]
EMPTY = {"accounts": [], "categories": [], "merchants": [], "securities": [], "entries": [], "trades": [],
         "prices": [], "held": [], "rates": [], "budget_categories": [], "budgeted": "0", "expected_income": "0", "csv": ""}


def uid(r):
    h = f"{r.getrandbits(128):032x}"
    return f"{h[:8]}-{h[8:12]}-4{h[13:16]}-8{h[17:20]}-{h[20:]}"


def text(ten_thousandths):
    """Exact decimal text of a whole number of ten-thousandths."""
    sign, n = ("-" if ten_thousandths < 0 else ""), abs(ten_thousandths)
    whole, part = divmod(n, 10_000)
    return f"{sign}{whole}.{part:04d}".rstrip("0").rstrip(".")


def cents(n):
    return text(n * 100)


def rates(r, currency, first, last):
    return [{"from": currency, "to": "USD", "date": d, "rate": text(10_800 + r.randrange(-600, 600))} for d in range(first, last + 1)]


def entry(r, account, type, date, amount, currency="USD", **more):
    return {"id": uid(r), "account": account, "type": type, "date": date, "amount": amount, "currency": currency,
            "name": "Entry", "category": "", "merchant": "", "kind": "standard", "excluded": False, **more}


def account(r, name, kind, currency="USD", balance="0"):
    return {"id": uid(r), "name": name, "kind": kind, "currency": currency, "balance": balance}


def cash(r, n):
    days = days_for(n)
    first = TODAY - days
    a = account(r, "Checking", "Depository", balance="2500")
    entries = [entry(r, a["id"], "opening_anchor", first, "10000")]
    for i in range(n):
        inflow = i % 8 == 0
        size = r.randrange(100, 300_000 if inflow else 40_000)
        entries.append(entry(r, a["id"], "transaction", first + 1 + i * (days - 1) // n, cents(-size if inflow else size), "EUR" if i % 10 == 3 else "USD"))
    for d in range(first + 90, TODAY, 90):
        entries.append(entry(r, a["id"], "reconciliation", d, cents(r.randrange(100_000, 2_000_000))))
    entries.append(entry(r, a["id"], "current_anchor", TODAY, "2500"))
    entries.sort(key=lambda e: e["date"])
    return {"accounts": [a], "entries": entries, "rates": rates(r, "EUR", first, TODAY)}


def invest(r, n):
    days, count = days_for(n), securities_for(n)
    first = TODAY - days
    a = account(r, "Brokerage", "Investment", balance="50000")
    securities = [uid(r) for _ in range(count)]
    prices, level = [], [r.randrange(200_000, 3_000_000) for _ in securities]
    at = {}
    for d in range(first, TODAY + 1):
        for i, s in enumerate(securities):
            level[i] = max(10_000, level[i] + r.randrange(-level[i] // 50, level[i] // 50 + 1))
            at[i, d] = level[i]
            if d % 7 not in (2, 3):  # day 2 was a Saturday
                prices.append({"security": s, "date": d, "price": text(level[i])})
    trades, held = [], [0] * count
    for t in range(n // 20):
        i, d = t % count, first + 1 + t * (days - 1) // (n // 20)
        sell = held[i] > 4 and r.randrange(3) == 0
        qty = -r.randrange(1, held[i]) if sell else r.randrange(1, 20)
        held[i] += qty
        price = at[i, d]
        trades.append({"id": uid(r), "security": securities[i], "date": d, "qty": str(qty), "price": text(price), "amount": text(qty * price)})
    entries = [entry(r, a["id"], "opening_anchor", first, "100000")]
    return {"accounts": [a], "securities": securities, "entries": entries, "trades": trades, "prices": prices,
            "held": [{"security": s, "qty": str(held[i]), "price": text(at[i, TODAY]), "amount": text(held[i] * at[i, TODAY])} for i, s in enumerate(securities)]}


def book(r, n):
    days = days_for(n)
    first = TODAY - days
    accounts = [account(r, "Checking", "Depository"), account(r, "Savings", "Depository"), account(r, "Card", "CreditCard"), account(r, "Euro", "Depository", "EUR")]
    categories = []
    for i in range(40):
        parent = categories[i % 10]["id"] if i >= 10 else ""
        # Roots 0 and 1 and their children are income, the other 32 are expenses.
        categories.append({"id": uid(r), "name": f"Category {i:02d}", "parent": parent, "classification": "income" if i % 10 < 2 else "expense"})
    merchants = [{"id": uid(r), "name": f"Merchant {i:02d}"} for i in range(20)]
    earning, spending = [c["id"] for c in categories if c["classification"] == "income"], [c["id"] for c in categories if c["classification"] == "expense"]
    entries = []
    for i in range(n):
        inflow = i % 9 == 0
        euro = i % 5 == 4
        size = r.randrange(100, 400_000 if inflow else 30_000)
        category = r.choice(earning if inflow else spending) if i % 12 else ""
        kind = {17: "funds_movement", 23: "one_time", 29: "cc_payment", 31: "loan_payment"}.get(i % 40, "standard")
        entries.append(entry(r, accounts[3 if euro else i % 3]["id"], "transaction", first + 1 + i * days // n, cents(-size if inflow else size), "EUR" if euro else "USD",
                             name=NAMES[r.randrange(10)] if i % 3 else f"Card purchase at store number {r.randrange(40)}",
                             category=category, merchant=r.choice(merchants)["id"] if i % 2 else "", kind=kind, excluded=i % 50 == 7))
    expenses = [c for c in categories if c["classification"] == "expense"]
    plan = [{"id": uid(r), "category": c["id"], "budgeted": "400" if not c["parent"] else "100"} for c in expenses]
    return {"accounts": accounts, "categories": categories, "merchants": merchants, "entries": entries,
            "rates": rates(r, "EUR", first, TODAY), "budget_categories": plan, "budgeted": "4000", "expected_income": "9000"}


def transfer(r, n):
    days = days_for(n)
    first = TODAY - days
    accounts = [account(r, "Checking", "Depository"), account(r, "Savings", "Depository"), account(r, "Card", "CreditCard"), account(r, "Mortgage", "Loan")]
    entries, pairs = [], n // 20
    # No two pairs share an amount, and an amount's cents modulo 3 say what it is. So each transfer
    # has exactly one partner and the answer does not depend on how a side breaks ties.
    for p in range(pairs):
        size, day = 3 * (1_000 + p) + 2, first + 1 + p * (days - 6) // pairs
        entries.append(entry(r, accounts[0]["id"], "transaction", day, cents(size)))
        entries.append(entry(r, accounts[1 + p % 3]["id"], "transaction", day + r.randrange(0, 5), cents(-size)))
    for i in range(n - 2 * pairs):
        inflow = i % 6 == 0
        size = 3 * r.randrange(30, 60_000)
        entries.append(entry(r, accounts[i % 3]["id"], "transaction", first + 1 + i * (days - 1) // (n - 2 * pairs), cents(-(size + 1) if inflow else size)))
    entries.sort(key=lambda e: (e["date"], e["id"]))
    return {"accounts": accounts, "entries": entries}


def csv(r, n):
    lines = ["date,amount,name,category,tags,account,currency,notes"]
    for i in range(n):
        amount = f'"{"-" if i % 5 else ""}{r.randrange(1, 9)},{r.randrange(1000):03d}.{r.randrange(100):02d}"' if i % 4 == 0 else f'{"-" if i % 5 else ""}{r.randrange(1, 900)}.{r.randrange(100):02d}'
        name = f'"Shop ""{i % 90}"", main street"' if i % 7 == 0 else f"Shop {i % 900}"
        lines.append(f"{1 + i % 12:02d}/{1 + i % 28:02d}/2024,{amount},{name},Category {i % 40},a|tag {i % 90},Checking,{'EUR' if i % 10 == 0 else ''},{'' if i % 3 else ' a note '}")
    return {"csv": "\n".join(lines) + "\n"}


def sheet(r, n):
    accounts = [account(r, f"Account {i:04d}", KINDS[i % 9], ["USD", "EUR", "GBP"][i % 3 if i % 2 else 0], cents(r.randrange(100, 50_000_000))) for i in range(n)]
    return {"accounts": accounts, "rates": rates(r, "EUR", TODAY, TODAY) + rates(r, "GBP", TODAY, TODAY)}


def days_for(n):
    return DAYS.get(n, max(30, min(3_650, n // 3)))


def securities_for(n):
    return SECURITIES.get(n, 3)


def write(folder, kind, make, n):
    data = {"dataset": kind, "size": n, "today": TODAY, "currency": "USD", **EMPTY, **make(random.Random(f"{kind}-{n}"), n)}
    with open(os.path.join(folder, f"{kind}-{n}.json"), "w") as f:
        json.dump(data, f, separators=(",", ":"))


def numbers(s):
    return [int(x) for x in s.split(",") if x]


if __name__ == "__main__":
    p = argparse.ArgumentParser()
    p.add_argument("dir")
    p.add_argument("--sizes", type=numbers, default=[1_000, 10_000, 100_000])
    p.add_argument("--accounts", type=numbers, default=[10, 100, 1_000])
    a = p.parse_args()
    os.makedirs(a.dir, exist_ok=True)
    for size in a.sizes:
        for made in (cash, invest, book, transfer, csv):
            write(a.dir, made.__name__, made, size)
    for size in a.accounts:
        write(a.dir, "sheet", sheet, size)
