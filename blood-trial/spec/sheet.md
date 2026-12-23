# Balance sheet and balance charts

Source: `app/models/balance_sheet.rb` and `app/models/balance_sheet/` (`account_totals`, `classification_group`, `account_group`, `net_worth_series_builder`), `app/models/balance/chart_series_builder.rb`, `app/models/account/chartable.rb`, and the types, display names, colors and classification of `app/models/concerns/accountable.rb`. Fixtures: `fixtures/sheet.json` (from the Ruby tests), `fixtures/sheet_oracle.json` (from running Rails).

## Inputs (plain values in the port)

- `accounts`: id, type, status, currency, balance (4 decimal places), whether a sync is under way.
- `balances`: per account and day, the stored columns: `flows_factor` (1 or -1), start cash, start non-cash, four flows, market flows, two adjustments. The generated columns (`start_balance`, `end_cash_balance`, `end_non_cash_balance`, `end_balance`) follow from them, see `balance_forward.md`.
- `rates`: from, to, date, rate. Any number, zero and negative included.
- the family's currency, and today.

Currency codes in rates are compared with the raw text of the account's and the family's currency, letter case included. A rate from a currency to itself is used if one is stored.

## Balance sheet

```
visible   = accounts whose status is active or draft
converted = balance * (rate(account currency, family currency, exactly today) or 1)
side      = liability for CreditCard, Loan, OtherLiability; asset otherwise
total     = sum of converted, not rounded
net worth = assets total - liabilities total
```

Each side is grouped by account type. Groups come in this order, and a type with no visible account has no group:

| Type | Name | Color | Key |
|---|---|---|---|
| Depository | Cash | `#875BF7` | depository |
| Investment | Investments | `#1570EF` | investment |
| Crypto | Crypto | `#737373` | crypto |
| Property | Properties | `#06AED4` | property |
| Vehicle | Vehicles | `#F23E94` | vehicle |
| OtherAsset | Other Assets | `#12B76A` | other_asset |
| CreditCard | Credit Cards | `#F13636` | credit_card |
| Loan | Loans | `#D444F1` | loan |
| OtherLiability | Other Liabilities | `#737373` | other_liability |

- Weight of a group: 0 if the side's total is 0, else `group total / side total * 100`. Ruby's quotient has 32 significant digits. Weights can be negative or above 100 when balances of both signs meet.
- The sides are called Assets (icon `plus`) and Liabilities (icon `minus`).
- DOM id of a group: `[mobile_]{tab, or the side}_{key}`.
- A group, a side or the sheet is syncing when any visible account in it is.
- The family's currency must be known as soon as an amount is shown as money; its letter case does not matter there.

## Chart

Input: a set of accounts, a target currency, a period, an interval (`1 day`, `1 week` or `1 month`), a favorable direction and a view.

```
days: start; then repeatedly the day before plus the interval, while <= end; and end itself, once

for each day d:
  for each account:
    b    = its latest balance dated <= d;  none: the account adds nothing
    rate = the latest rate(account currency, target) dated <= d, or 1
    balance view:  value += b.end_balance      * b.flows_factor * rate;  previous += b.start_balance      * ...
    cash view:     value += b.end_cash_balance * b.flows_factor * rate;  previous += b.start_cash_balance * ...
    holdings view: value += b.end_non_cash_balance * rate,               previous += b.start_non_cash_balance * rate
                   only when b.flows_factor is 1
  negate both if the favorable direction is down
  balance and cash views: round both to 4 places, half away from zero
  point: day, value, trend from previous to value
```

- **Months step from the day before**, so a short month moves all later ones: January 31, February 28, March 28.
- **The rounding is not in the SQL.** The aliases `end_balance`, `end_cash_balance`, `start_balance` and `start_cash_balance` are also columns of `Balance` with a scale of 4, so ActiveRecord rounds what it reads. `end_holdings_balance` and `start_holdings_balance` are not columns and keep every digit.
- A balance's own currency is not looked at.
- The status of the accounts is not looked at here; callers choose the accounts. They are a set: an id given twice counts once.
- A negative total that rounds to 0 is a negative zero in Ruby. It equals 0 and is formatted as 0, but its JSON amount is `"-0.0"`.
- The interval is `1 day` unless given; an explicit `nil` means the period's own.
- With no accounts there are no points at all. With accounts and no balances every point is 0.
- The series' own trend compares its last point with its first. With no points it raises.

**One account** (`Account#balance_series`): target is the account's own currency; favorable is up for an asset and down for a liability, so a debt is shown as a positive amount; the interval defaults to the period's (by day up to 366 days, by week beyond). The view must be `balance`, `cash_balance` or `holdings_balance`, else `ArgumentError: Invalid view type`. A sparkline is this over the last 30 days.

**Net worth** (`BalanceSheet#net_worth_series`): visible accounts, the family's currency, favorable up, always by day.

## What touches the outside

| Ruby | Here |
|---|---|
| PostgreSQL: `accounts`, `balances`, `exchange_rates` | plain inputs |
| PostgreSQL: `syncs`. An account is syncing when it has a sync that is pending or syncing and was created less than 5 minutes ago | a flag on the account |
| Clock: `Date.current` for the sheet's rates and the default period | an argument, or the calendar service |
| `config/currencies.yml` | the currency table service of `money` |
| `Rails.cache` around the account rows, the net worth series, sparklines and sync status | left to the caller |
| Session time zone: `generate_series` works on timestamps with time zone. Rails sets the session to UTC, so no day is lost or doubled by daylight saving | whole days |
| I18n for `date_formatted` | English, see `series.md` |

## Left undefined by Ruby

1. **The order of accounts inside a group.** The query has no `ORDER BY`. The port keeps the order of the input; the oracle sorts what Rails returns into that order.
2. **Two balances of one account on one day.** The unique index includes the currency, so an account that changed currency can have them. `ORDER BY date DESC LIMIT 1` picks either. The port takes the first in the input. No oracle case, since Rails has no answer.

## Bugs and surprises in the original

Reproduced, each with an oracle case unless noted:

1. **A gap repeats the last change.** On a day with no balance the point carries the start and end of the last day that had one, so "+50" on Monday is shown again on Tuesday and Wednesday.
2. **Weekly and monthly points show one day's change**, not the change since the point before.
3. **Two rules for a missing rate.** The sheet wants a rate dated today, the chart takes the latest one. When today's rate has not arrived yet, the sheet counts 100 EUR as 100 USD while the chart converts it with yesterday's rate, and the two net worths on the dashboard disagree.
4. **A missing rate counts as 1**, silently, before the first stored rate.
5. **A liability's balance row with factor 1** (the column's default) counts as an asset in charts, while the sheet goes by the account's type.
6. **Holdings of liabilities are always 0**, and the cash and holdings views round differently.
7. **The monthly chart drifts** to the 28th after a February, and stays there.

Not reproduced, because the port has no cache and no views. The first two were confirmed by running Rails with a memory cache:

8. **The cached sheet outlives its day.** The key of `balance_sheet_account_rows` holds no date: it changes only when a sync completes or an account is updated. With rates of 2 on one day and 3 on the next, the next day still showed the first day's total.
9. **The cached sheet outlives the family's currency.** The key has no currency either. After switching a family from USD to EUR, an account of 100 EUR was shown as 200 EUR, the old dollar amount under the new sign.
10. **The dashboard raises for a family whose accounts are all disabled.** `series.trend` on an empty series raises `ActiveModel::ValidationError` (confirmed). The page draws the chart when `accounts.any?`, which counts disabled accounts, and the partial calls `series.trend` before its own check for `nil`, which can never be true (read from the views, not run).
11. **`Accountable.balance_money(family)`** has no caller, and counts active accounts only where everything else counts drafts too. Not ported.

What the columns allow and the models forbid: a null balance raises `TypeError`, an unknown type `NoMethodError`, a null currency gets a rate of 1. An account whose status is null or unknown is hidden (checked by hand in Rails; the port cannot hold such a status).

## Regenerating the fixtures

```sh
bin/dx oracle test/models/balance_sheet_test.rb test/models/balance/chart_series_builder_test.rb \
  test/models/account/chartable_test.rb        # once per database: loads the schema
bin/dx rails bin/rails runner -e test blood-trial/tools/oracle/sheet.rb
```

The script runs in one transaction that empties the tables and is rolled back. Its output is the same every time. The Ruby test dates count from today; the fixture fixes today at 2025-06-15.
