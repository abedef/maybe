# Forward balance calculator

Source: `app/models/balance/`. Fixtures: `fixtures/balance_forward.json` (from the Ruby tests) and `fixtures/balance_forward_oracle.json` (337 ledgers run through Rails; see `balance_reverse.md` for how to regenerate it).

## Inputs (plain values in the port)

- `account`: `type`, `currency`, `classification` (liability for Loan, CreditCard, OtherLiability; else asset), `balance_type` (cash: Depository, CreditCard; non_cash: Property, Vehicle, OtherAsset, Loan, OtherLiability; investment: Investment, Crypto; anything else is an error).
- `entries`: valuation (kind opening_anchor | current_anchor | reconciliation), transaction, trade. Each has date, amount, currency. A valuation's amount is the balance. A trade's amount is qty * price (buy positive).
- `holdings`: date, amount, currency. `rates`: (from, to, date) -> rate. `today`.

`ff` (flows_factor) = +1 for asset, -1 for liability.

## Fixture conventions

Dates are `date_offset` integers relative to `today`. A case has `account` or `account_variants` (run once per variant). `expected_flows_factor` applies to every row. `assert_dates` is always `exact_set`. `start_balance` and the `end_*` fields come from the formulas below, not from the calculator.

## Algorithm

```
convert(x, date) = x.amount                       if x.currency == account.currency
                 = x.amount * (rate(x.currency, account.currency, date) or 1)
entries, holdings: amounts replaced by convert(), using each item's own date
holdings_value(d) = sum of converted holding amounts dated d   (0 if none)

anchor = the opening_anchor valuation, if any
start_date = anchor.date if anchor
           else min(earliest valuation date, earliest non-valuation entry date - 1 day)
           else today
opening = anchor.amount if anchor else 0          (unconverted)
end_date = max(latest entry date, latest holding date), else today

cash_of(total, d) = total - holdings_value(d)   investment
                  = total                       cash
                  = 0                           non_cash

start_cash = cash_of(opening, start_date)
start_non_cash = opening - start_cash

for d in start_date..end_date (inclusive, daily):
  day = transactions and trades dated d
  signed = sum(day.amount); if asset: signed = -signed

  v = valuation dated d (any kind, including the opening anchor)
  if v:
    end_cash = cash_of(v.amount, d)
    end_non_cash = v.amount - end_cash
  else:
    end_cash = 0 if non_cash else start_cash + signed
    end_non_cash = start_non_cash + signed    if Loan
                 = holdings_value(d)          if investment
                 = start_non_cash             otherwise

  txn_in  = |sum of transaction amounts < 0|   txn_out  = sum of transaction amounts >= 0
  trade_in = |sum of trade amounts < 0|        trade_out = sum of trade amounts >= 0
  all four flows start at 0
  if Loan:               non_cash_inflows = txn_in; non_cash_outflows = txn_out
  else if not non_cash:  cash_inflows = txn_in + trade_in; cash_outflows = txn_out + trade_out
                         non_cash_inflows = trade_out; non_cash_outflows = trade_in

  net_market_flows = investment ? holdings_value(d) - holdings_value(d - 1)
                                  - (non_cash_inflows - non_cash_outflows) : 0
  cash_adjustments = non_cash ? 0
                   : end_cash - start_cash - (cash_inflows - cash_outflows) * ff
  non_cash_adjustments = non_cash ? end_non_cash - start_non_cash
                                    - (non_cash_inflows - non_cash_outflows) * ff : 0

  emit { date: d, currency, balance: end_cash + end_non_cash, cash_balance: end_cash,
         start_cash_balance: start_cash, start_non_cash_balance: start_non_cash,
         flows, net_market_flows, adjustments, flows_factor: ff }
  start_cash, start_non_cash = end_cash, end_non_cash
```

Flows are still computed on valuation days; the adjustment absorbs the difference.

## Generated columns (Postgres, stored)

```
start_balance        = start_cash_balance + start_non_cash_balance
end_cash_balance     = start_cash_balance + (cash_inflows - cash_outflows) * ff + cash_adjustments
end_non_cash_balance = start_non_cash_balance + (non_cash_inflows - non_cash_outflows) * ff
                       + net_market_flows + non_cash_adjustments
end_balance          = end_cash_balance + end_non_cash_balance
```

The calculator returns unsaved rows, so these are nil until persisted. The test helper recomputes them and asserts `cash_balance == end_cash_balance` and `balance == end_balance` on every row.

## Rounding

Confirmed by running Rails 7.2 (`fixtures/balance_forward_oracle.json`, cases `tie-*`, `below-half-*`, `more-than-4-places*`, `rounds-twice`):

- `amount * rate` is exact, then **each** converted entry and holding amount is rounded to 4 decimal places before any summing: `converted_entry.amount = ...` (sync_cache.rb:24, :37) writes a `decimal(19,4)` attribute, which Rails rounds to the column scale on assignment. Two entries of 0.0001 at a rate of 0.5 make 0.0002, not 0.0001.
- The mode is **half away from zero**: 0.00005 becomes 0.0001 and -0.00005 becomes -0.0001.
- An amount given with more than 4 places is rounded once when it is stored and again after conversion.

Later steps only add, subtract and negate, so storing the rows changes nothing; the oracle checks that on every row. `exchange_rates.rate` is unbounded numeric.

## Opening anchor in a foreign currency

Confirmed by the same run (cases `foreign-opening-anchor-*`). The opening balance is the anchor's own amount, not converted. The same entry is also the valuation of its day, and that one is converted. So 100 EUR at 1.2 gives a first row that starts at 100, ends at 120 and has an adjustment of 20.

## Database and clock touchpoints

- `account.entries.order(:date)` (sync cache), `account.holdings` (sync cache), `entries.order(:date).last`, `holdings.order(:date).last` (end date).
- `account.valuations.opening_anchor.first`, earliest valuation, earliest non-valuation entry (start date and opening balance).
- `ExchangeRate.find_or_fetch_rate`: a table lookup that, on a miss, may call an external rate provider and insert the result; on failure the calculator falls back to rate 1.
- `Date.current` (application time zone): start date when the account has no entries, end date when it has no entries and no holdings.
- Every entry of the account counts, including those marked `excluded`; neither calculator reads that column.
- `account.id`, `account.currency`, `classification` (a generated column on `accounts`), `accountable_type`.

## Not exported

Nothing: all 14 tests are cases. `security_prices` is always empty; the calculator never reads them.
